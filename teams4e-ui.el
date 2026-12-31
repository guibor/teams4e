;;; teams4e-ui.el --- Native Microsoft Teams user interface. -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; This file provides the asynchronous Teams UI.  A bundled Python adapter
;; consumes short-lived Graph tokens; Emacs owns selection, rendering,
;; composition, and capture.

;;; Code:

(require 'button)
(require 'browse-url)
(require 'cl-lib)
(require 'comint)
(require 'dom)
(require 'json)
(require 'teams4e-config)
(require 'shr)
(require 'subr-x)
(require 'tabulated-list)
(require 'time-date)
(require 'url-util)

(declare-function org-end-of-meta-data "org" (&optional full))
(declare-function org-entry-put "org" (pom property value))
(declare-function org-entry-get "org" (pom property &optional inherit literal-nil))
(declare-function org-map-entries "org" (func &optional match scope &rest skip))
(declare-function org-reveal "org")
(declare-function org-show-context "org" (&optional key))
(declare-function org-capture-string "org-capture" (string &optional keys))
(declare-function teams4e-capture-current-thread "advanced")
(declare-function teams4e-bulk-action "advanced")
(declare-function teams4e-toggle-selection "advanced")
(declare-function teams4e-toggle-visible-selections "advanced")
;;;###autoload
(autoload 'teams4e-toggle-unread-filter "teams4e-advanced"
          "Toggle unread-only filtering on the active inbox view." t)
(autoload 'teams4e-snooze-quick "teams4e-advanced"
          "Snooze the current Teams conversation for the default duration." t)
(autoload 'teams4e-snooze "teams4e-advanced"
          "Choose a Teams conversation snooze wake time." t)
(autoload 'teams4e-find-chat "teams4e-advanced"
          "Fuzzy-select any existing Teams chat." t)
(autoload 'teams4e-new-chat "teams4e-advanced"
          "Create a new Teams direct or group chat." t)
(defalias 'teams-unread-filter #'teams4e-toggle-unread-filter)
(declare-function teams4e--refresh-current-view "advanced")
(declare-function teams4e-search-refresh "teams4e-advanced" ())
(declare-function teams4e-availability-refresh "teams4e-meetings" ())
(declare-function teams4e--meeting-view-p "advanced")
(declare-function teams4e--snoozed-view-p "advanced")
(declare-function teams4e--render-channel-thread "advanced")
(declare-function teams4e-thread-next "advanced")
(declare-function teams4e-thread-previous "advanced")
(declare-function teams4e-mark-read-later "advanced")
(declare-function agent-shell-markdown-replace-markup
                  "agent-shell-markdown" (&rest arguments))
(defvar agent-shell-markdown-table-zebra-stripe)
(declare-function teams4e-analyze-view "teams4e-companion" ())

(defvar org-capture-templates)
(defvar er/try-expand-list)
(defvar teams4e--omit-markdown-images nil
  "When non-nil, omit HTML images from generated Markdown.")
(defvar teams4e--export-image-function nil
  "During file export, render an image using its source, label and message.")
(defvar teams4e--export-message nil)
(declare-function er/enable-mode-expansions "expand-region-core" (mode add-fn))

;; Defined as user options in config.el; declarations keep standalone byte
;; compilation useful without duplicating defaults.
(defvar teams4e-bootstrap-program)
(defvar teams4e-credentials-file)
(defvar teams4e-token-command)
(defvar teams4e-credential-server-name)
(defvar teams4e-credential-server-url)
(defvar teams4e-use-persistent-backend)
(defvar teams4e-mock-mode)
(defvar teams4e-mock-state-file)
(defvar teams4e-capture-file)
(defvar teams4e-cache-file)
(defvar teams4e-cache-first)
(defvar teams4e-app-command)
(defvar teams4e-browser-command)
(defvar teams4e-chat-metadata-limit)
(defvar teams4e-confirm-send)
(defvar teams4e-default-content-type)
(defvar teams4e-default-view)
(defvar teams4e-display-images)
(defvar teams4e-message-renderer)
(defvar teams4e-reader-center-latest)
(defvar teams4e-highlight-code-blocks)
(defvar teams4e-draft-directory)
(defvar teams4e-export-directory)
(defvar teams4e-image-cache-directory)
(defvar teams4e-image-download-concurrency)
(defvar teams4e-image-max-height)
(defvar teams4e-image-max-width)
(defvar teams4e-index-width)
(defvar teams4e-mark-read-on-open)
(defvar teams4e-mock-delay-ms)
(defvar teams4e-member-enrichment-concurrency)
(defvar teams4e-member-enrichment-limit)
(defvar teams4e-meeting-enrichment-concurrency)
(defvar teams4e-meeting-enrichment-limit)
(defvar teams4e-meeting-upcoming-days)
(defvar teams4e-load-more-count)
(defvar teams4e-message-days)
(defvar teams4e-message-limit)
(defvar teams4e-message-order)
(defvar teams4e-offline-mode)
(defvar teams4e-preview-delay)
(defvar teams4e-preview-cache-seconds)
(defvar teams4e-preview-message-limit)
(defvar teams4e-preview-on-move)
(defvar teams4e-performance-history-size)
(defvar teams4e-redraw-coalesce-delay)
(defvar teams4e-state-file)
(defvar teams4e-status-style)

(defvar teams4e--process-sequence 0)
(defvar teams4e--server-sequence 0)
(defvar teams4e--server-process nil)
(defvar teams4e--server-fingerprint nil)
(defvar teams4e--server-pending (make-hash-table :test #'eql))
(defvar teams4e--performance-events nil)
(defconst teams4e--server-stdout-noise-limit 8
  "Maximum consecutive non-protocol stdout lines tolerated from the server.")

(cl-defstruct (teams4e-request
               (:constructor teams4e--make-request (id)))
  "Handle for one request sent through the persistent backend transport."
  id
  cancelled)
(defvar teams4e--chats nil)
(defvar teams4e--active-view nil)
(defvar teams4e--active-query nil)
(defvar teams4e--active-filter-name nil)

(defun teams4e--default-view ()
  "Return the configured default inbox view, falling back to inbox."
  (if (boundp 'teams4e-default-view)
      teams4e-default-view
    'inbox))

(defun teams4e--ensure-active-view ()
  "Initialize `teams4e--active-view' from config when unset."
  (unless teams4e--active-view
    (setq teams4e--active-view (teams4e--default-view))))
(defvar teams4e--connected-as nil)
(defvar teams4e--connected-user-id nil)
(defvar teams4e--member-cache (make-hash-table :test #'equal))
(defvar teams4e--member-inflight (make-hash-table :test #'equal))
(defvar teams4e--member-event-checks (make-hash-table :test #'equal)
  "Last addition checked per chat, even if people have since left.")
(defvar-local teams4e--missing-added-members nil
  "Unresolved user IDs in the rendered chat's membership notices.")
(defvar teams4e-meeting-enrichment-timeout)
(defvar teams4e-meeting-context-cache-seconds)
(defvar teams4e--meeting-inflight (make-hash-table :test #'equal))
(defvar teams4e--meeting-enrichment-timeouts (make-hash-table :test #'equal))
(defconst teams4e--no-members 'teams4e--no-members)
(defvar teams4e--favorites (make-hash-table :test #'equal))
(defvar teams4e--muted (make-hash-table :test #'equal))
(defvar teams4e--handled (make-hash-table :test #'equal))
(defvar teams4e--snoozed (make-hash-table :test #'equal))
(defvar teams4e--snooze-timer nil
  "Single timer for the next persisted snooze expiry.")
(defvar teams4e--saved-views (make-hash-table :test #'equal))
(defvar teams4e--captured-chat-table (make-hash-table :test #'equal)
  "Ephemeral chat-ID snapshot derived from the configured Org capture file.")
(defvar teams4e--captured-chat-signature nil
  "File signature used to invalidate the ephemeral Org capture snapshot.")
(defvar teams4e--captured-chat-checked-at 0.0
  "Time when the Org capture snapshot last checked its source signature.")
(defconst teams4e--captured-chat-check-seconds 5.0
  "Minimum interval between capture-file metadata checks during redraws.")
(defvar teams4e--read-overrides (make-hash-table :test #'equal))
(defvar teams4e--read-state-inflight (make-hash-table :test #'equal)
  "Read-state rollback snapshots awaiting server confirmation, keyed by chat ID.")
(defvar teams4e--pending-send-read-states (make-hash-table :test #'equal)
  "Pre-send read states awaiting the outgoing chat-list marker.")
(defvar teams4e--state-loaded nil)
(defvar teams4e--window-configurations
  (make-hash-table :test #'eq :weakness 'key)
  "Window configurations saved before entering the Teams workspace.")
(defvar teams4e--inhibit-reader-follow nil
  "Non-nil while a reader command is deliberately managing headers itself.")
(defconst teams4e--recent-buffer-name "*Teams Recent*")
(defconst teams4e--read-buffer-name "*Teams Read*")
(defconst teams4e--preview-buffer-name teams4e--read-buffer-name
  "Compatibility name for the singleton Teams reader.")
(defconst teams4e--channel-preview-buffer-name
  teams4e--read-buffer-name
  "Compatibility name for the singleton Teams reader.")
(defconst teams4e--error-buffer-name "*M365 Errors*")
(defconst teams4e--recent-format
  [("Status" 6 nil)
   ("Message time" 16 t)
   ("Type" 8 t)
   ("Conversation" 28 t)
   ("Star" 4 nil)
   ("Last message" 0 nil)]
  "Aligned columns used by message-oriented Teams views.")
(defconst teams4e--meeting-recent-format
  [("Status" 6 nil)
   ("When" 27 t :pad-right 2)
   ("Conversation" 28 t :pad-right 2)
   ("Response" 18 t :pad-right 2)
   ("Location" 20 t :pad-right 2)
   ("Star" 4 nil)
   ("Last message" 0 nil)]
  "Calendar-first aligned columns used by meeting-only Teams views.")

(defconst teams4e--snoozed-recent-format
  [("Status" 6 nil)
   ("Wake time" 16 t)
   ("Type" 8 t)
   ("Conversation" 28 t)
   ("Star" 4 nil)
   ("Last message" 0 nil)]
  "Wake-time columns used by the dedicated Snoozed view.")

(defvar-local teams4e--process nil)
(defvar-local teams4e--chat nil)
(defvar-local teams4e--messages nil)
(defvar-local teams4e--loaded-at nil)
(defvar-local teams4e--loaded-update nil)
(defvar-local teams4e--loaded-all nil)
(defvar-local teams4e--initial-messages-shown nil)
(defvar-local teams4e--cached-reader-view nil
  "Reader position after cached content, until the first live response.")
(defvar-local teams4e--chat-render-state nil)
(defvar-local teams4e--reader-managed-display nil)
(defvar-local teams4e--render-on-return nil)
(defvar teams4e--recent-chat-cache nil
  "Bounded, disposable raw-message snapshots; live responses remain authoritative.")
(defvar teams4e--request-progress-callback nil
  "Dynamically bound optional callback for partial persistent responses.")
(defvar-local teams4e--message-order nil)
(defvar-local teams4e--request-id 0)
;; The singleton reader changes major mode between chats and channel threads.
;; Reusing a generation after that change could accept an old cache callback.
(put 'teams4e--request-id 'permanent-local t)
(defvar-local teams4e--preview-timer nil)
(defvar-local teams4e--inbox-source-label nil)
(defvar-local teams4e--automatic-preview-p nil)
(defvar-local teams4e--pending-message-id nil)
(defvar-local teams4e--jump-to-bottom-on-render nil)
(defvar-local teams4e--meeting-context nil)
(defvar-local teams4e--recent-redraw-timer nil)
(defvar-local teams4e--meeting-process nil)
(defvar-local teams4e--meeting-request-id 0)
(put 'teams4e--meeting-request-id 'permanent-local t)
(defvar-local teams4e--image-processes nil)
(defvar-local teams4e--image-queue nil)
(defvar-local teams4e--image-active 0)
(defvar teams4e-compose-edit-mode)
(declare-function teams4e-compose--start-editor "teams4e-compose" (target reply-to))
(declare-function teams4e-compose--display "teams4e-compose" (buffer origin target))
(declare-function teams4e-compose--render-body "teams4e-compose" (source))
(declare-function teams4e-compose--save-draft "teams4e-advanced" ())
(declare-function teams4e-forward-message "teams4e-advanced" (&optional multiple))
(declare-function teams4e--create-new-chat-for-people "teams4e-advanced" (people))
(defvar teams4e-compose--register-image)
(declare-function teams4e-compose--image-directory "teams4e-compose" ())
(declare-function teams4e-outbox-submit "teams4e-outbox" ())
(defvar-local teams4e-compose--editor 'text)
(defvar-local teams4e-compose--schedule nil)
(defvar-local teams4e-compose--outbox-id nil)
(defvar-local teams4e-compose--outbox-revision nil)
(defvar-local teams4e-compose--outbox-busy nil)
(defvar-local teams4e-compose--direct-busy nil)
(defvar-local teams4e-compose--target nil)
(defvar-local teams4e-compose--origin nil)
(defvar-local teams4e-compose--reply-to nil)
(defvar-local teams4e-compose--attachments nil)
(defvar-local teams4e-compose--mentions nil)
(defvar-local teams4e-compose--content-type "text")
(defvar-local teams4e-compose--draft-timer nil)
(defvar-local teams4e-compose--draft-file nil)
(defvar-local teams4e--message-selection-overlay nil
  "Overlay emphasizing the explicitly selected transcript message.")
(defvar teams4e--cache-first-open nil
  "Dynamically bound while a newly selected chat performs its initial load.")
(defvar teams4e--chat-directory nil)
(defvar teams4e--chat-directory-account nil)

;; Defined by advanced.el; declarations keep the shared message renderer able
;; to resolve relative hosted-content URLs in channel thread buffers.
(defvar teams4e-channel--team)
(defvar teams4e-channel--channel)
(defvar teams4e-channel--root)

(defface teams4e-own-sender
  '((t :weight bold))
  "Face for the signed-in user's display name in message headers."
  :group 'teams4e)

(defface teams4e-message-selection
  '((t :inherit region :weight bold :extend t :box (:line-width 1)))
  "High-contrast face for an explicitly selected complete message."
  :group 'teams4e)

(defface teams4e-other-sender
  '((t :inherit font-lock-keyword-face :weight semi-bold))
  "Face for another participant's message header."
  :group 'teams4e)

(defface teams4e-unread
  '((t :weight bold))
  "Face for unread chat rows."
  :group 'teams4e)

(defface teams4e-type-direct
  '((t :inherit font-lock-keyword-face :weight semi-bold))
  "Face for one-to-one Teams chat labels."
  :group 'teams4e)

(defface teams4e-type-group
  '((t :inherit font-lock-function-name-face :weight semi-bold))
  "Face for group Teams chat labels."
  :group 'teams4e)

(defface teams4e-type-meeting
  '((t :inherit font-lock-warning-face :weight semi-bold))
  "Face for meeting Teams chat labels."
  :group 'teams4e)

(defface teams4e-type-channel
  '((t :inherit success :weight semi-bold))
  "Face for Teams channel labels."
  :group 'teams4e)

(defface teams4e-meeting-conflict
  '((t :inherit font-lock-warning-face :weight bold))
  "Face for meeting overlap warnings."
  :group 'teams4e)

;; Recalculate existing frames when this layer is reloaded in a live session.
(face-spec-set 'teams4e-unread '((t :weight bold))
               'face-defface-spec)

(defface teams4e-day-separator
  '((t :inherit shadow :weight semi-bold))
  "Face for transcript date separators."
  :group 'teams4e)

(defface teams4e-event
  '((t :inherit shadow :slant italic))
  "Face for readable Teams system-event summaries."
  :group 'teams4e)

(defface teams4e-image-label
  '((t :inherit link :weight semi-bold))
  "Face for inline Teams image labels."
  :group 'teams4e)

(defun teams4e--stale-package-backend-p (path)
  "Return non-nil when PATH names a removed versioned teams4e backend."
  (and (stringp path)
       (string-equal (file-name-nondirectory path) "teams4e-graph")
       (string-match-p
        "/teams4e-[^/]+/bin/teams4e-graph\\'"
        (expand-file-name path))
       (not (file-executable-p path))))

(defun teams4e--executable ()
  "Resolve the configured passive Graph backend executable."
  (let* ((configured (and (boundp 'teams4e-backend-program)
                          teams4e-backend-program))
         (explicit (and configured
                        (string-match-p "/" configured)
                        (expand-file-name configured)))
         (bundled
          (expand-file-name "bin/teams4e-graph"
                            teams4e--package-directory))
         (candidates
          (append
           (and explicit (list explicit))
           (and configured (list (executable-find configured)))
           (and (teams4e--stale-package-backend-p explicit)
                (list bundled)))))
    (or (seq-find (lambda (path)
                    (and (stringp path) (file-executable-p path)))
                  candidates)
        (user-error
         (concat "The teams4e Graph backend is unavailable; check "
                 "`teams4e-backend-program`")))))

(defun teams4e--configure-process-environment ()
  "Configure the current dynamic subprocess environment for Graph access."
  (setenv "TEAMS4E_TOKEN_COMMAND"
          (and teams4e-token-command (json-encode teams4e-token-command)))
  (setenv "TEAMS4E_CREDENTIALS"
          (expand-file-name teams4e-credentials-file))
  (setenv "TEAMS4E_BOOTSTRAP_COMMAND" teams4e-bootstrap-program)
  (setenv "TEAMS4E_CREDENTIAL_SERVER_NAME" teams4e-credential-server-name)
  (setenv "TEAMS4E_CREDENTIAL_SERVER_URL" teams4e-credential-server-url)
  (setenv "TEAMS4E_CACHE" (expand-file-name teams4e-cache-file))
  (setenv "TEAMS4E_MOCK" (if teams4e-mock-mode "1" nil))
  (setenv "TEAMS4E_MOCK_STATE"
          (and teams4e-mock-mode
               (expand-file-name teams4e-mock-state-file)))
  (setenv "TEAMS4E_MOCK_DELAY_MS"
          (and teams4e-mock-mode
               (number-to-string (max 0 teams4e-mock-delay-ms)))))

(defun teams4e--redacted-args (args)
  "Return ARGS with private outgoing content hidden for diagnostics."
  (let (result redact-next)
    (dolist (arg args (nreverse result))
      (push (if redact-next "<content redacted>" arg) result)
      (setq redact-next (member arg '("--message" "--comment" "--payload" "--draft"))))))

(defun teams4e--performance-operation (args)
  "Return a content-free operation label for backend ARGS."
  (cond
   ((teams4e--args-prefix-p '("teams" "cache" "chat" "list") args)
    "Cache chat list")
   ((teams4e--args-prefix-p '("teams" "chat" "list") args)
    "Live chat list")
   ((teams4e--args-prefix-p '("teams" "chat" "member" "batch") args)
    "Member enrichment")
   ((teams4e--args-prefix-p '("teams" "meeting" "event" "batch") args)
    "Calendar event batch")
   ((teams4e--args-prefix-p '("teams" "meeting" "context") args)
    "Meeting context")
   ((teams4e--args-prefix-p '("teams" "meeting") args)
    "Meeting operation")
   ((teams4e--args-prefix-p '("teams" "chat" "message" "list") args)
    "Chat messages")
   ((teams4e--args-prefix-p '("teams" "cache" "chat" "message") args)
    "Cached chat messages")
   ((teams4e--args-prefix-p '("teams" "sync") args) "Cache sync")
   ((teams4e--args-prefix-p '("teams" "search") args) "Search")
   ((teams4e--args-prefix-p '("status") args) "Status")
   (t "Backend operation")))

(defun teams4e--performance-argument-count (args)
  "Return the non-sensitive request item count represented by ARGS."
  (cond
   ((teams4e--args-prefix-p '("teams" "chat" "member" "batch") args)
    (seq-count (lambda (arg) (string-equal arg "--chatId")) args))
   ((teams4e--args-prefix-p '("teams" "meeting" "event" "batch") args)
    (when-let ((encoded (cadr (member "--meetings" args))))
      (condition-case nil
          (length (json-parse-string encoded :array-type 'list))
        (error nil))))))

(defun teams4e--performance-result-count (payload)
  "Return a safe top-level item count for backend PAYLOAD."
  (cond
   ((vectorp payload) (length payload))
   ((and (listp payload) (consp (car payload)) (consp (caar payload)))
    (length payload))
   ((vectorp (teams4e--get payload 'value))
    (length (teams4e--get payload 'value)))
   ((and (listp (teams4e--get payload 'value))
         (teams4e--get payload 'value))
    (length (teams4e--get payload 'value)))))

(cl-defun teams4e--record-performance
    (operation duration-ms &key transport status items)
  "Record one redacted in-memory performance event for OPERATION."
  (let ((limit (max 0 teams4e-performance-history-size)))
    (when (> limit 0)
      (push (list :time (current-time)
                  :operation operation
                  :transport (or transport "local")
                  :status (or status "ok")
                  :items items
                  :duration-ms duration-ms)
            teams4e--performance-events)
      (when (> (length teams4e--performance-events) limit)
        (setcdr (nthcdr (1- limit) teams4e--performance-events) nil)))))

(defun teams4e--performance-row (event)
  "Return one report row for redacted performance EVENT."
  (format "%-8s  %-28s %-10s %-8s %6s %9.1f\n"
          (format-time-string "%H:%M:%S" (plist-get event :time))
          (truncate-string-to-width (plist-get event :operation) 28 nil nil t)
          (truncate-string-to-width (plist-get event :transport) 10 nil nil t)
          (truncate-string-to-width (plist-get event :status) 8 nil nil t)
          (or (plist-get event :items) "-")
          (plist-get event :duration-ms)))

(defun teams4e--insert-performance-summary (events)
  "Insert a per-operation timing summary for redacted EVENTS."
  (let (summary)
    (dolist (event events)
      (let* ((operation (plist-get event :operation))
             (duration (plist-get event :duration-ms))
             (cell (assoc operation summary)))
        (if cell
            (setcdr cell
                    (list (1+ (nth 0 (cdr cell)))
                          (+ duration (nth 1 (cdr cell)))
                          (max duration (nth 2 (cdr cell)))))
          (setq summary
                (append summary
                        (list (cons operation (list 1 duration duration))))))))
    (insert "Summary\n")
    (insert "Operation                       Calls  Total ms   Mean ms    Max ms\n")
    (insert "------------------------------ ----- --------- --------- ---------\n")
    (dolist (cell summary)
      (pcase-let ((`(,calls ,total ,maximum) (cdr cell)))
        (insert (format "%-30s %5d %9.1f %9.1f %9.1f\n"
                        (truncate-string-to-width (car cell) 30 nil nil t)
                        calls total (/ total calls) maximum))))
    (insert "\nRecent events\n")))

;;;###autoload
(defun teams4e-performance-report (&optional clear)
  "Display redacted in-memory request and rendering timings.

With prefix argument CLEAR, discard existing timings before displaying the
report.  No message bodies, titles, participants, IDs, URLs, or tokens are
stored or shown."
  (interactive "P")
  (when clear (setq teams4e--performance-events nil))
  (let ((buffer (get-buffer-create "*Teams Performance*"))
        (events (reverse teams4e--performance-events)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Teams performance report\n\n")
        (insert (format "Mode: %s | Backend: %s | Events: %d\n\n"
                        (cond (teams4e-mock-mode "mock")
                              (teams4e-offline-mode "offline")
                              (t "live"))
                        (if teams4e-use-persistent-backend
                            "persistent" "one-shot")
                        (length events)))
        (when events (teams4e--insert-performance-summary events))
        (insert "Time      Operation                    Transport  Status    Items  Duration\n")
        (insert "--------  ---------------------------- ---------- -------- ------ ---------\n")
        (if events
            (dolist (event events)
              (insert (teams4e--performance-row event)))
          (insert "No performance events recorded yet.\n"))
        (insert "\nThis report contains counts and timings only; content and IDs are excluded.\n")
        (goto-char (point-min))
        (special-mode)))
    (pop-to-buffer buffer)))

(defun teams4e--command-string (args)
  "Return a shell-quoted diagnostic command for ARGS."
  (mapconcat #'shell-quote-argument
             (cons (teams4e--executable) (teams4e--redacted-args args))
             " "))

(defun teams4e--redacted-detail (args detail)
  "Remove exact outgoing message or comment values from diagnostic DETAIL."
  (let ((redacted detail))
    (dolist (option '("--message" "--comment" "--payload") redacted)
      (let ((value (cadr (member option args))))
        (when (and (stringp redacted) (stringp value)
                   (not (string-empty-p value)))
          (setq redacted
                (replace-regexp-in-string
                 (regexp-quote value) "<content redacted>" redacted t t)))))))

(defun teams4e--report-error (args status detail &optional quiet)
  "Record a failed invocation of ARGS with STATUS and DETAIL; QUIET only logs."
  (let ((buffer (get-buffer-create teams4e--error-buffer-name)))
    (with-current-buffer buffer
      (goto-char (point-max))
      (insert (format-time-string "[%Y-%m-%d %H:%M:%S] "))
      (insert (format "exit %s: %s\n" status (teams4e--command-string args)))
      (setq detail (teams4e--redacted-detail args detail))
      (unless (string-empty-p (string-trim detail))
        (insert (string-trim-right detail) "\n"))
      (insert "\n"))
    (unless quiet
      (display-buffer buffer)
      (message "Teams Graph command failed; see %s" teams4e--error-buffer-name))))

(defun teams4e--cancel-process (process)
  "Cancel PROCESS or persistent request without reporting a failure."
  (cond
   ((and (processp process) (process-live-p process))
    (process-put process 'teams4e-cancelled t)
    (delete-process process))
   ((teams4e-request-p process)
    (setf (teams4e-request-cancelled process) t)
    (when-let* ((pending (gethash (teams4e-request-id process)
                                 teams4e--server-pending))
                (server (plist-get pending :server)))
      (when (and (processp server) (process-live-p server))
        (ignore-errors
          (process-send-string
           server (concat (json-serialize
                           `((cancel . ,(teams4e-request-id process)))) "\n")))))
    (remhash (teams4e-request-id process) teams4e--server-pending))))

(defun teams4e--request-live-p (request)
  "Return non-nil while REQUEST can still deliver a backend callback."
  (cond
   ((processp request) (process-live-p request))
   ((teams4e-request-p request)
    (and (not (teams4e-request-cancelled request))
         (gethash (teams4e-request-id request)
                  teams4e--server-pending)))
   (t nil)))

(cl-defun teams4e--run (args callback &optional error-callback)
  "Run the Teams Graph backend with ARGS asynchronously.

CALLBACK receives standard output after a successful exit.  ERROR-CALLBACK,
when non-nil, receives the exit status and combined diagnostic text."
  (let* ((program (teams4e--executable))
         (sequence (cl-incf teams4e--process-sequence))
         (stdout (generate-new-buffer (format " *m365-%d-out*" sequence)))
         (stderr (generate-new-buffer (format " *m365-%d-err*" sequence)))
         (process-environment (copy-sequence process-environment))
         (program-dir (file-name-directory program))
         process)
    (teams4e--configure-process-environment)
    (setenv "PATH" (concat program-dir path-separator (or (getenv "PATH") "")))
    (setq process
          (make-process
           :name (format "m365-%d" sequence)
           :buffer stdout
           :stderr stderr
           :command (cons program args)
           :coding 'utf-8-unix
           :connection-type 'pipe
           :noquery t
           :sentinel
           (lambda (proc _event)
             (when (memq (process-status proc) '(exit signal))
               (let* ((status (process-exit-status proc))
                      (cancelled (process-get proc 'teams4e-cancelled))
                      (out (when (buffer-live-p stdout)
                             (with-current-buffer stdout (buffer-string))))
                      (err (when (buffer-live-p stderr)
                             (with-current-buffer stderr (buffer-string))))
                      (detail (concat (or err "") (or out ""))))
                 (unwind-protect
                     (unless cancelled
                       (condition-case callback-error
                           (if (zerop status)
                               (when callback (funcall callback (or out "")))
                             (if error-callback
                                 (funcall error-callback status detail)
                               (teams4e--report-error args status detail)))
                         (error
                          (teams4e--report-error
                           args "callback"
                           (error-message-string callback-error)))))
                   (when (buffer-live-p stdout) (kill-buffer stdout))
                   (when (buffer-live-p stderr) (kill-buffer stderr))))))))
    process))

(defun teams4e--args-prefix-p (prefix args)
  "Return non-nil when string list ARGS begins with PREFIX."
  (equal prefix (seq-take args (length prefix))))

(defun teams4e--persistent-command-p (program args)
  "Return non-nil when PROGRAM can safely serve ARGS persistently."
  (and teams4e-use-persistent-backend
       (string-equal (file-name-nondirectory program)
                     "teams4e-graph")
       (or
        (teams4e--args-prefix-p '("status") args)
        (and (teams4e--args-prefix-p '("teams" "cache") args)
             (not (teams4e--args-prefix-p
                   '("teams" "cache" "clear") args)))
        (teams4e--args-prefix-p '("teams" "sync") args)
        (teams4e--args-prefix-p '("teams" "search") args)
        (and (teams4e--args-prefix-p '("teams" "meeting") args)
             (not (teams4e--args-prefix-p
                   '("teams" "meeting" "propose" "send") args))
             (not (teams4e--args-prefix-p
                   '("teams" "meeting" "respond") args)))
        (teams4e--args-prefix-p '("teams" "team" "list") args)
        (teams4e--args-prefix-p '("teams" "channel" "list") args)
        (teams4e--args-prefix-p '("teams" "channel" "message" "list") args)
        (teams4e--args-prefix-p '("teams" "channel" "reply" "list") args)
        (teams4e--args-prefix-p '("teams" "user" "search") args)
        (teams4e--args-prefix-p '("teams" "user" "profile") args)
        (teams4e--args-prefix-p '("teams" "user" "presence") args)
        (teams4e--args-prefix-p '("teams" "chat" "list") args)
        (teams4e--args-prefix-p '("teams" "chat" "directory") args)
        (teams4e--args-prefix-p '("teams" "chat" "get") args)
        (teams4e--args-prefix-p
         '("teams" "chat" "member" "batch") args)
        (teams4e--args-prefix-p
         '("teams" "chat" "member" "list") args)
        (teams4e--args-prefix-p '("teams" "chat" "message" "list") args)
        (teams4e--args-prefix-p '("teams" "chat" "message" "export") args)
        (teams4e--args-prefix-p '("teams" "chat" "message" "snapshot") args))))

(defun teams4e--current-server-fingerprint (program)
  "Return the non-secret configuration fingerprint for PROGRAM."
  (list (file-truename program)
        ;; A staged executable keeps the same path across updates. Include its
        ;; modules so live reload cannot silently keep running old Python code.
        (mapcar
         (lambda (file)
           (let ((attrs (file-attributes file)))
             (list file (file-attribute-modification-time attrs)
                   (file-attribute-size attrs))))
         (cons program
               (directory-files (file-name-directory program) t
                                "\\`teams4e_.*\\.py\\'")))
        (expand-file-name teams4e-credentials-file)
        teams4e-bootstrap-program
        teams4e-token-command
        teams4e-credential-server-name
        teams4e-credential-server-url
        (expand-file-name teams4e-cache-file)
        teams4e-mock-mode
        (and teams4e-mock-mode
             (expand-file-name teams4e-mock-state-file))
        (and teams4e-mock-mode teams4e-mock-delay-ms)))

(defun teams4e--fail-server-requests (server detail)
  "Fail pending requests owned by SERVER with DETAIL."
  (let (ids)
    (maphash
     (lambda (id pending)
       (when (eq server (plist-get pending :server))
         (push id ids)))
     teams4e--server-pending)
    (dolist (id ids)
      (when-let ((pending (gethash id teams4e--server-pending)))
        (remhash id teams4e--server-pending)
        (let ((request (plist-get pending :request))
              (error-callback (plist-get pending :error-callback))
              (args (plist-get pending :args)))
          (unless (teams4e-request-cancelled request)
            (if error-callback
                (funcall error-callback "server" detail)
              (teams4e--report-error args "server" detail))))))))

(defun teams4e--stop-server (&optional detail)
  "Stop the persistent backend and optionally fail requests with DETAIL."
  (when-let ((server teams4e--server-process))
    (setq teams4e--server-process nil
          teams4e--server-fingerprint nil)
    (process-put server 'teams4e-intentional-stop t)
    (when detail (teams4e--fail-server-requests server detail))
    (unless detail
      (let (ids)
        (maphash
         (lambda (id pending)
           (when (eq server (plist-get pending :server)) (push id ids)))
         teams4e--server-pending)
        (dolist (id ids) (remhash id teams4e--server-pending))))
    (when (process-live-p server) (delete-process server))
    (when-let ((stderr (process-get server 'teams4e-stderr-buffer)))
      (when (buffer-live-p stderr) (kill-buffer stderr)))))

(defun teams4e--server-line-preview (line)
  "Return a bounded, token-redacted diagnostic preview of LINE."
  (let* ((redacted
          (replace-regexp-in-string
           "eyJ[[:alnum:]_.-]+" "<token redacted>" line t t))
         (quoted (prin1-to-string redacted)))
    (truncate-string-to-width quoted 240 nil nil "...")))

(defun teams4e--record-server-stdout-noise (server text)
  "Record non-protocol stdout TEXT from SERVER and return whether to continue."
  (let* ((count (1+ (or (process-get server 'teams4e-stdout-noise-count) 0)))
         (preview (teams4e--server-line-preview text)))
    (process-put server 'teams4e-stdout-noise-count count)
    (with-current-buffer (get-buffer-create teams4e--error-buffer-name)
      (goto-char (point-max))
      (insert (format-time-string "[%Y-%m-%d %H:%M:%S] "))
      (insert (format "[warning] ignored persistent backend stdout: %s\n\n"
                      preview)))
    (if (> count teams4e--server-stdout-noise-limit)
        (progn
          (teams4e--stop-server
           (format "Persistent backend emitted too much non-JSON stdout; last line: %s"
                   preview))
          nil)
      t)))

(defun teams4e--dispatch-server-line (server line)
  "Extract and dispatch one protocol response from SERVER output LINE.

Python startup hooks can write a banner before the backend owns stdout.  Ignore
and record that bounded noise; if an envelope is glued to it, retain the JSON
suffix beginning with its top-level ID field."
  (let* ((line (string-trim line))
         (response-start
          (string-match "{[[:space:]]*\"id\"[[:space:]]*:" line)))
    (if (not response-start)
        (unless (string-empty-p line)
          (teams4e--record-server-stdout-noise server line))
      (let ((prefix (substring line 0 response-start)))
        (when (or (string-empty-p prefix)
                  (teams4e--record-server-stdout-noise server prefix))
          (teams4e--handle-server-response
           server (substring line response-start)))))))

(defun teams4e--handle-server-response (server line)
  "Dispatch one persistent SERVER response encoded by LINE."
  (condition-case parse-error
      (let* ((response
              (json-parse-string line :object-type 'alist :array-type 'list
                                 :null-object nil :false-object nil))
             (id (teams4e--get response 'id))
             (pending (and (integerp id)
                           (gethash id teams4e--server-pending))))
        (process-put server 'teams4e-stdout-noise-count 0)
        (when pending
          (unless (teams4e--get response 'progress)
            (remhash id teams4e--server-pending))
          (let ((request (plist-get pending :request))
                (callback (plist-get pending
                                     (if (teams4e--get response 'progress)
                                         :progress-callback :callback)))
                (error-callback (plist-get pending :error-callback))
                (args (plist-get pending :args)))
            (unless (teams4e-request-cancelled request)
              (unless (teams4e--get response 'progress)
                (teams4e--record-backend-timings args (teams4e--get response 'timings)))
              (condition-case callback-error
                  (if (teams4e--get response 'ok)
                      (when callback
                        (funcall callback (teams4e--get response 'result)))
                    (let ((detail (or (teams4e--get response 'error)
                                      "Persistent backend request failed")))
                      (if error-callback
                          (funcall error-callback "server" detail)
                        (teams4e--report-error args "server" detail))))
                (error
                 (teams4e--report-error
                  args "callback" (error-message-string callback-error))))))))
    (error
     (teams4e--stop-server
      (format "Invalid persistent backend JSON %s: %s"
              (teams4e--server-line-preview line)
              (error-message-string parse-error))))))

(defun teams4e--record-backend-timings (args timings)
  "Record only known numeric stage TIMINGS, never backend content or IDs."
  (dolist (stage '((queueMs . "queue") (authMs . "auth")
                   (throttleMs . "throttle") (httpMs . "HTTP") (cacheMs . "cache")))
    (let ((value (teams4e--get timings (car stage)))
          (calls (teams4e--get timings 'httpCalls)))
      (when (and (numberp value) (>= value 0))
        (teams4e--record-performance
         (concat (teams4e--performance-operation args) " / " (cdr stage))
         value :transport "backend"
         :items (and (eq (car stage) 'httpMs) (integerp calls) calls))))))

(defun teams4e--server-filter (server chunk)
  "Accumulate and dispatch newline-delimited responses from SERVER CHUNK."
  ;; Only scan new bytes. Joining the partial line on every chunk made a
  ;; large JSON response quadratic before JSON parsing had even started.
  (let ((parts (process-get server 'teams4e-partial))
        (start 0) end lines)
    ;; A running backend can survive a live Lisp package update.
    (when (stringp parts) (setq parts (list parts)))
    (while (setq end (string-search "\n" chunk start))
      (let ((tail (substring chunk start end)))
        (push (if parts (mapconcat #'identity (nreverse (cons tail parts)) "") tail)
              lines))
      (setq start (1+ end) parts nil))
    (when (< start (length chunk)) (push (substring chunk start) parts))
    (process-put server 'teams4e-partial parts)
    (dolist (line (nreverse lines))
      (teams4e--dispatch-server-line server line))))

(defun teams4e--server-sentinel (server _event)
  "Handle termination of persistent backend SERVER."
  (when (memq (process-status server) '(exit signal))
    (let* ((stderr-buffer (process-get server 'teams4e-stderr-buffer))
           (stderr (and (buffer-live-p stderr-buffer)
                        (with-current-buffer stderr-buffer (buffer-string))))
           (intentional (process-get server 'teams4e-intentional-stop)))
      (when (eq server teams4e--server-process)
        (setq teams4e--server-process nil
              teams4e--server-fingerprint nil))
      (unless intentional
        (teams4e--fail-server-requests
         server
         (if (string-empty-p (string-trim (or stderr "")))
             "Persistent backend exited unexpectedly"
           (string-trim stderr))))
      (when (buffer-live-p stderr-buffer) (kill-buffer stderr-buffer)))))

(defun teams4e--ensure-server (program)
  "Return a live persistent backend for PROGRAM and current configuration."
  (let ((fingerprint (teams4e--current-server-fingerprint program)))
    (unless (and (processp teams4e--server-process)
                 (process-live-p teams4e--server-process)
                 (equal fingerprint teams4e--server-fingerprint))
      (teams4e--stop-server "Backend updated or reconfigured; retry interrupted reads")
      (let* ((process-environment (copy-sequence process-environment))
             (program-dir (file-name-directory program))
             (stderr (generate-new-buffer " *m365-server-errors*")))
        (teams4e--configure-process-environment)
        (setenv "PATH" (concat program-dir path-separator
                                (or (getenv "PATH") "")))
        (setq teams4e--server-process
              (make-process
               :name "m365-server"
               :buffer nil
               :stderr stderr
               :command (list program "serve")
               :coding 'utf-8-unix
               :connection-type 'pipe
               :noquery t
               :filter #'teams4e--server-filter
               :sentinel #'teams4e--server-sentinel)
              teams4e--server-fingerprint fingerprint)
        (process-put teams4e--server-process
                     'teams4e-stderr-buffer stderr)))
    teams4e--server-process))

(defun teams4e--run-json-persistent
    (program args callback &optional error-callback)
  "Send ARGS through persistent PROGRAM and invoke parsed JSON CALLBACK."
  (let* ((server (teams4e--ensure-server program))
         (id (cl-incf teams4e--server-sequence))
         (request (teams4e--make-request id)))
    (puthash id
             (list :request request :server server :args args
                   :progress-callback teams4e--request-progress-callback
                   :callback callback :error-callback error-callback)
             teams4e--server-pending)
    (condition-case send-error
        (process-send-string
         server
         (concat
          (json-serialize
           (append `((id . ,id) (args . ,(vconcat args)))
                   (when teams4e--request-progress-callback
                     '((progress . t)))))
          "\n"))
      (error
       (remhash id teams4e--server-pending)
       (teams4e--stop-server)
       (signal (car send-error) (cdr send-error))))
    request))

(defun teams4e--run-json-once (args callback &optional error-callback)
  "Run one-shot backend ARGS and pass parsed JSON to CALLBACK."
  (teams4e--run
   args
   (lambda (output)
     (condition-case parse-error
         (funcall callback
                  (json-parse-string
                   (string-trim output)
                   :object-type 'alist
                   :array-type 'list
                   :null-object nil
                   :false-object nil))
       (error
        (if error-callback
            (funcall error-callback
                     "JSON"
                     (format "%s\nOutput:\n%s"
                             (error-message-string parse-error) output))
          (teams4e--report-error
           args "JSON" (error-message-string parse-error))))))
   error-callback))

(defun teams4e--run-json (args callback &optional error-callback)
  "Run the Teams backend with ARGS and pass parsed JSON to CALLBACK.

ERROR-CALLBACK has the same contract as in `teams4e--run'."
  (let* ((json-args (if (member "--output" args)
                        args
                      (append args '("--output" "json"))))
         (program (teams4e--executable))
         (persistent (teams4e--persistent-command-p program json-args))
         (operation (teams4e--performance-operation json-args))
         (argument-count (teams4e--performance-argument-count json-args))
         (started (float-time))
         (success
          (lambda (payload)
            (teams4e--record-performance
             operation (* 1000.0 (- (float-time) started))
             :transport (if persistent "persistent" "one-shot")
             :status "ok"
             :items (or argument-count
                        (teams4e--performance-result-count payload)))
            (when callback (funcall callback payload))))
         (failure
          (lambda (status detail)
            (teams4e--record-performance
             operation (* 1000.0 (- (float-time) started))
             :transport (if persistent "persistent" "one-shot")
             :status (format "error:%s" status)
             :items argument-count)
            (if error-callback
                (funcall error-callback status detail)
              (teams4e--report-error json-args status detail)))))
    (if persistent
        (condition-case nil
            (teams4e--run-json-persistent program json-args success failure)
          (error
           (setq persistent nil)
           (teams4e--run-json-once json-args success failure)))
      (teams4e--run-json-once json-args success failure))))

(defun teams4e--get (object key)
  "Read KEY from JSON alist OBJECT using symbol or string keys."
  (when (listp object)
    (or (alist-get key object)
        (alist-get (if (symbolp key) (symbol-name key) key)
                   object nil nil #'equal))))

(defun teams4e--dig (object &rest keys)
  "Read nested KEYS from JSON alist OBJECT."
  (dolist (key keys object)
    (setq object (teams4e--get object key))))

(defun teams4e--payload-list (payload)
  "Normalize an array or Graph-style value wrapper in PAYLOAD."
  (cond
   ((vectorp payload) (append payload nil))
   ((teams4e--get payload 'value)
    (teams4e--payload-list (teams4e--get payload 'value)))
   ((null payload) nil)
   ;; A JSON array parsed as a list begins with an alist, whose first item is
   ;; itself a cons.  A single JSON object begins directly with a key/value.
   ((and (listp payload) (consp (car payload)) (consp (caar payload))) payload)
   (t (list payload))))

(defun teams4e--format-date (value &optional long)
  "Format ISO date VALUE for display, using LONG format when requested."
  (if (not (and (stringp value) (not (string-empty-p value))))
      ""
    (condition-case nil
        (format-time-string (if long "%Y-%m-%d %H:%M" "%b %e %H:%M")
                            (date-to-time value))
      (error value))))

(defun teams4e--local-day-key (value)
  "Return VALUE's calendar day in the local Emacs time zone."
  (when (and (stringp value) (not (string-empty-p value)))
    (condition-case nil
        (format-time-string "%Y-%m-%d" (date-to-time value))
      (error (car (split-string value "T"))))))

(defun teams4e--day-heading (value)
  "Return a readable local day heading for ISO timestamp VALUE."
  (condition-case nil
      (let* ((time (date-to-time value))
             (day (format-time-string "%Y-%m-%d" time))
             (today (format-time-string "%Y-%m-%d"))
             (yesterday
              (format-time-string
               "%Y-%m-%d" (time-subtract nil (days-to-time 1))))
             (prefix (cond ((equal day today) "Today - ")
                           ((equal day yesterday) "Yesterday - ")
                           (t ""))))
        (concat prefix
                (format "%s, %s %d, %s"
                        (format-time-string "%A" time)
                        (format-time-string "%B" time)
                        (string-to-number (format-time-string "%d" time))
                        (format-time-string "%Y" time))))
    (error value)))

(defun teams4e--message-time-label (value)
  "Return VALUE as a compact local transcript time."
  (if (not (and (stringp value) (not (string-empty-p value))))
      "Time unavailable"
    (condition-case nil
        (format-time-string "%H:%M" (date-to-time value))
      (error value))))

(defun teams4e--utf8-safe-string (string)
  "Return STRING with characters that UTF-8 cannot encode removed.

Compose buffers can pick up invalid codepoints from input methods or pasted
Teams markup.  Draft persistence uses UTF-8 JSON files, so strip those before
writing temporary files."
  (when (stringp string)
    (with-temp-buffer
      (dotimes (index (length string))
        (let ((char (aref string index)))
          (when (and (characterp char)
                     (<= char #x10FFFF)
                     (not (and (>= char #xFDD0) (<= char #xFDEF)))
                     (or (memq char '(?\n ?\t)) (>= char #x20)))
            (insert (char-to-string char)))))
      (buffer-string))))

(defun teams4e--org-date (value)
  "Format ISO date VALUE as an inactive Org timestamp."
  (condition-case nil
      (format-time-string "[%Y-%m-%d %a %H:%M]" (date-to-time value))
    (error (format-time-string "[%Y-%m-%d %a %H:%M]"))))

(defun teams4e--html-to-text (html)
  "Render Teams HTML fragment HTML as readable plain text."
  (if (not (and (stringp html) (string-match-p "<[^>]+>" html)))
      (string-trim (or html ""))
    (condition-case nil
        (with-temp-buffer
          (insert "<html><body>" html "</body></html>")
          (let ((dom (libxml-parse-html-region (point-min) (point-max)))
                (shr-inhibit-images t)
                (shr-use-colors nil)
                (shr-use-fonts nil))
            (erase-buffer)
            (shr-insert-document dom)
            (string-trim (buffer-string))))
      (error
       (string-trim
        (replace-regexp-in-string "<[^>]+>" " " (or html "")))))))

(defun teams4e--event-detail-type (message)
  "Return MESSAGE's short Graph system-event detail type."
  (when-let* ((detail (teams4e--get message 'eventDetail))
              (odata-type (teams4e--get detail (intern "@odata.type")))
              ((stringp odata-type)))
    (string-remove-suffix
     "EventMessageDetail"
     (car (last (split-string odata-type "\\." t))))))

(defun teams4e--event-identity-name (identity)
  "Return the best display name represented by event IDENTITY."
  (or (teams4e--dig identity 'user 'displayName)
      (teams4e--dig identity 'application 'displayName)
      (teams4e--dig identity 'device 'displayName)
      (teams4e--get identity 'displayName)))

(defun teams4e--event-member-id (member)
  "Return the user ID from a flat or nested event MEMBER."
  (let ((id (or (teams4e--dig member 'user 'id)
                (teams4e--get member 'userId)
                (teams4e--get member 'id))))
    (and (stringp id) (not (string-blank-p id)) id)))

(defun teams4e--event-member-name (member names)
  "Resolve MEMBER using its event identity and the local NAMES index."
  (let ((id (teams4e--event-member-id member)))
    (seq-find (lambda (value) (and (stringp value) (not (string-blank-p value))))
              (list (teams4e--event-identity-name member)
                    (and id names (gethash id names))
                    (and id (equal id teams4e--connected-user-id) "You")
                    (teams4e--get member 'email)
                    (teams4e--get member 'mail)
                    (teams4e--get member 'userPrincipalName)))))

(defun teams4e--event-member-names (detail &optional names)
  "Describe only the affected members of DETAIL, resolving IDs via NAMES."
  (let ((unknown 0) result)
    (dolist (member (teams4e--payload-list (teams4e--get detail 'members)))
      (if-let ((name (teams4e--event-member-name member names)))
          (push name result)
        (cl-incf unknown)))
    (when (> unknown 0)
      (push (format "%d unknown member%s" unknown (if (= unknown 1) "" "s")) result))
    (nreverse result)))

(defun teams4e--format-duration (duration)
  "Format ISO 8601 DURATION compactly for a transcript."
  (if (not (and (stringp duration)
                (string-match
                 (concat "\\`P\\(?:\\([0-9]+\\)D\\)?T"
                         "\\(?:\\([0-9]+\\)H\\)?"
                         "\\(?:\\([0-9]+\\)M\\)?"
                         "\\(?:\\([0-9.]+\\)S\\)?\\'")
                 duration)))
      duration
    (let ((values (list (match-string 1 duration)
                        (match-string 2 duration)
                        (match-string 3 duration)
                        (match-string 4 duration)))
          (suffixes '("d" "h" "m" "s"))
          parts)
      (cl-mapc (lambda (value suffix)
                 (when value (push (concat value suffix) parts)))
               values suffixes)
      (if parts (string-join (nreverse parts) " ") duration))))

(defun teams4e--humanize-event-type (type)
  "Turn Graph event TYPE camel case into a readable label."
  (let ((case-fold-search nil))
    (capitalize
     (replace-regexp-in-string
      "\\([[:lower:][:digit:]]\\)\\([[:upper:]]\\)" "\\1 \\2"
      (or type "System event")))))

(defun teams4e--event-summary (message &optional names)
  "Summarize system MESSAGE using NAMES to resolve ID-only members."
  (let* ((detail (teams4e--get message 'eventDetail))
         (type (teams4e--event-detail-type message))
         (call-kind
          (pcase (teams4e--get detail 'callEventType)
            ("meeting" "Meeting")
            ("screenShare" "Screen share")
            (_ "Call")))
         (initiator
          (teams4e--event-identity-name
           (teams4e--get detail 'initiator)))
         (members
          (when (teams4e--get detail 'members)
            (teams4e--event-member-names
             detail (or names
                        (when-let ((id (teams4e--get message 'chatId)))
                          (teams4e--reactor-index nil `((id . ,id))))))))
         (base
          (pcase type
            ("callStarted" (format "%s started" call-kind))
            ("callEnded" (format "%s ended" call-kind))
            ("callRecording" (format "%s recording available" call-kind))
            ("callTranscript" (format "%s transcript available" call-kind))
            ("chatRenamed" "Chat renamed")
            ("channelRenamed" "Channel renamed")
            ("teamRenamed" "Team renamed")
            ("membersAdded" "Members added")
            ("membersDeleted" "Members removed")
            ("membersJoined" "Members joined")
            ("membersLeft" "Members left")
            ("messagePinned" "Message pinned")
            ("messageUnpinned" "Message unpinned")
            (_ (teams4e--humanize-event-type type)))))
    (concat
     base
     (cond
      ((and members (member type '("membersAdded" "membersDeleted"
                                   "membersJoined" "membersLeft")))
       (format ": %s" (string-join members ", ")))
      ((and initiator (member type '("callStarted" "chatRenamed"
                                     "channelRenamed" "teamRenamed")))
       (format " by %s" initiator))
      (t ""))
     (if-let ((duration (and (equal type "callEnded")
                             (teams4e--get detail 'callDuration))))
         (format " (%s)" (teams4e--format-duration duration))
       "")
     (cond
      ((and (equal type "chatRenamed")
            (teams4e--get detail 'chatDisplayName))
       (format ": %s" (teams4e--get detail 'chatDisplayName)))
      ((and (equal type "channelRenamed")
            (teams4e--get detail 'channelDisplayName))
       (format ": %s" (teams4e--get detail 'channelDisplayName)))
      ((and (equal type "teamRenamed")
            (teams4e--get detail 'teamDisplayName))
       (format ": %s" (teams4e--get detail 'teamDisplayName)))
      (t "")))))

(defun teams4e--system-event-p (message)
  "Return non-nil when MESSAGE represents a Teams system event."
  (or (equal (teams4e--get message 'messageType) "systemEventMessage")
      (teams4e--get message 'eventDetail)
      (equal (teams4e--dig message 'body 'content)
             "<systemEventMessage/>")))

(defun teams4e--message-body (message &optional names)
  "Return a readable body for Teams MESSAGE, using NAMES for system events."
  (let ((content (teams4e--dig message 'body 'content)))
    (cond
     ((teams4e--get message 'deletedDateTime) "[Deleted message]")
     ((teams4e--system-event-p message)
      (teams4e--event-summary message names))
     ((and (stringp content) (not (string-empty-p content)))
      (teams4e--html-to-text content))
     ((teams4e--get message 'subject))
     ((teams4e--get message 'summary))
     (t ""))))

(defun teams4e--message-sender (message)
  "Return a useful sender label for Teams MESSAGE."
  (or (teams4e--dig message 'from 'user 'displayName)
      (teams4e--dig message 'from 'application 'displayName)
      "Teams"))

(defun teams4e--chat-id (chat)
  "Return CHAT's identifier."
  (unless (and (listp chat) (keywordp (car chat)))
    (teams4e--get chat 'id)))

(defun teams4e--short-id (chat)
  "Return a stable short identifier for CHAT."
  (substring (md5 (or (teams4e--chat-id chat) "unknown")) 0 8))

(defun teams4e--load-state ()
  "Load non-secret local Teams UI state once per Emacs session."
  (unless teams4e--state-loaded
    (setq teams4e--state-loaded t
          teams4e--favorites (make-hash-table :test #'equal)
          teams4e--muted (make-hash-table :test #'equal)
          teams4e--handled (make-hash-table :test #'equal)
          teams4e--snoozed (make-hash-table :test #'equal)
          teams4e--saved-views (make-hash-table :test #'equal))
    (when (file-readable-p teams4e-state-file)
      (condition-case error-data
          (let* ((payload
                  (json-parse-string
                   (with-temp-buffer
                     (insert-file-contents teams4e-state-file)
                     (buffer-string))
                   :object-type 'alist :array-type 'list))
                 (favorites (teams4e--get payload 'favorites))
                 (muted (teams4e--get payload 'muted))
                 (handled (teams4e--get payload 'handled))
                 (snoozed (teams4e--get payload 'snoozed))
                 (saved-views (teams4e--get payload 'savedViews)))
            (dolist (chat-id favorites)
              (when (stringp chat-id)
                (puthash chat-id t teams4e--favorites)))
            (dolist (chat-id muted)
              (when (stringp chat-id)
                (puthash chat-id t teams4e--muted)))
            (dolist (item handled)
              (let ((chat-id (teams4e--get item 'chatId))
                    (marker (teams4e--get item 'marker)))
                (when (and (stringp chat-id) (stringp marker))
                  (puthash chat-id marker teams4e--handled))))
            (dolist (item snoozed)
              (let ((chat-id (teams4e--get item 'chatId))
                    (until (teams4e--get item 'until)))
                (when (and (stringp chat-id) (stringp until))
                  (puthash chat-id until teams4e--snoozed))))
            (dolist (view saved-views)
              (let ((name (or (teams4e--get view 'name)
                              (car-safe view)))
                    (query (or (teams4e--get view 'query)
                               (cdr-safe view))))
                (when (and (or (symbolp name) (stringp name))
                           (stringp query))
                  (puthash (if (symbolp name) (symbol-name name) name)
                           query teams4e--saved-views)))))
        (error
         (message "Ignoring invalid Teams state file: %s"
                  (error-message-string error-data)))))
    (teams4e--schedule-snooze-wake)))

(defun teams4e--schedule-snooze-wake ()
  "Arm one wall-clock timer, including overdue snoozes after a restart."
  (when (timerp teams4e--snooze-timer)
    (cancel-timer teams4e--snooze-timer))
  (setq teams4e--snooze-timer nil)
  (let (earliest)
    (maphash
     (lambda (_id until)
       (when-let ((time (ignore-errors (date-to-time until))))
         (when (or (not earliest) (time-less-p time earliest))
           (setq earliest time))))
     teams4e--snoozed)
    (when earliest
      (setq teams4e--snooze-timer
            (run-at-time (max 0.01 (float-time (time-subtract earliest nil))) nil
                         #'teams4e--wake-snoozes
                         teams4e--snoozed teams4e-state-file)))))

(defun teams4e--wake-snoozes (state file)
  "Expire due snoozes in STATE from FILE, without moving the reader."
  (when (and (eq state teams4e--snoozed) (equal file teams4e-state-file))
    (setq teams4e--snooze-timer nil)
    (let (expired)
      (maphash
       (lambda (id until)
         (when-let ((time (ignore-errors (date-to-time until))))
           (unless (time-less-p (current-time) time) (push id expired))))
       state)
      (dolist (id expired) (remhash id state))
      (if (not expired)
          (teams4e--schedule-snooze-wake)
        (unwind-protect
            (teams4e--save-state)
          (unless (timerp teams4e--snooze-timer)
            (teams4e--schedule-snooze-wake))
          (let ((teams4e--inhibit-reader-follow t))
            (teams4e--refresh-visible-recent)))
        (message "Teams: %d snooze%s expired; conversations are visible in matching views"
                 (length expired) (if (= 1 (length expired)) "" "s"))))))

(defun teams4e--save-state ()
  "Persist local Teams UI state atomically with private permissions."
  (let* ((file (expand-file-name teams4e-state-file))
         (directory (file-name-directory file))
         favorites muted handled snoozed saved-views)
    (make-directory directory t)
    (let ((temporary
           (make-temp-file (expand-file-name ".teams-state-" directory))))
      (maphash (lambda (chat-id enabled)
                 (when enabled (push chat-id favorites)))
               teams4e--favorites)
      (maphash (lambda (chat-id enabled)
                 (when enabled (push chat-id muted)))
               teams4e--muted)
      (maphash (lambda (chat-id marker)
                 (when (and (stringp chat-id) (stringp marker))
                   (push `((chatId . ,chat-id) (marker . ,marker)) handled)))
               teams4e--handled)
      (maphash (lambda (chat-id until)
                 (when (and (stringp chat-id) (stringp until))
                   (push `((chatId . ,chat-id) (until . ,until)) snoozed)))
               teams4e--snoozed)
      (maphash (lambda (name query)
                 (push `((name . ,name) (query . ,query)) saved-views))
               teams4e--saved-views)
      (let ((record-less-p
             (lambda (left right)
               (string< (teams4e--get left 'chatId)
                        (teams4e--get right 'chatId))))
            (sorted-views
             (sort saved-views
                   (lambda (left right)
                     (string< (teams4e--get left 'name)
                              (teams4e--get right 'name))))))
        (unwind-protect
            (progn
              (let ((coding-system-for-write 'utf-8-unix))
                (with-temp-file temporary
                  (insert
                   (json-serialize
                    `((favorites . ,(vconcat (sort favorites #'string<)))
                      (muted . ,(vconcat (sort muted #'string<)))
                      (handled . ,(vconcat (sort handled record-less-p)))
                      (snoozed . ,(vconcat (sort snoozed record-less-p)))
                      (savedViews . ,(vconcat sorted-views)))))
                  (insert "\n")))
              (set-file-modes temporary #o600)
              (rename-file temporary file t))
          (when (file-exists-p temporary) (delete-file temporary))))))
  (teams4e--schedule-snooze-wake))

(defun teams4e--favorite-p (chat)
  "Return non-nil when CHAT is a local favorite."
  (teams4e--load-state)
  (gethash (teams4e--chat-id chat) teams4e--favorites))

(defun teams4e--server-suppressed-p (chat)
  "Return non-nil when Graph marks CHAT hidden or muted.

Microsoft Graph documents `viewpoint.isHidden'.  The `isMuted' checks are
best-effort compatibility with tenants that include a richer viewpoint."
  (or (teams4e--dig chat 'viewpoint 'isHidden)
      (teams4e--dig chat 'viewpoint 'isMuted)
      (teams4e--get chat 'isMuted)
      (teams4e--get chat 'isHiddenForAllMembers)))

(defun teams4e--muted-p (chat)
  "Return non-nil when CHAT is suppressed from the relevant inbox."
  (teams4e--load-state)
  (or (gethash (teams4e--chat-id chat) teams4e--muted)
      (teams4e--server-suppressed-p chat)))

(defun teams4e--chat-marker (chat)
  "Return CHAT's current stable marker for handled-until-new state."
  (or (teams4e--dig chat 'lastMessagePreview 'id)
      (teams4e--get chat 'lastUpdatedDateTime)
      (teams4e--chat-id chat)))

(defun teams4e--handled-p (chat)
  "Return non-nil when CHAT is handled and no newer message has appeared."
  (teams4e--load-state)
  (let ((stored (gethash (teams4e--chat-id chat)
                         teams4e--handled)))
    (and (stringp stored)
         (equal stored (teams4e--chat-marker chat)))))

(defun teams4e--snoozed-until (chat)
  "Return CHAT's active snooze expiry string, or nil when it has expired."
  (teams4e--load-state)
  (let ((until (gethash (teams4e--chat-id chat)
                        teams4e--snoozed)))
    (and (stringp until)
         (condition-case nil
             (time-less-p (current-time) (date-to-time until))
           (error nil))
         until)))

(defun teams4e--snoozed-p (chat)
  "Return non-nil when CHAT has an active local snooze."
  (not (null (teams4e--snoozed-until chat))))

(defun teams4e--triaged-p (chat)
  "Return non-nil when CHAT is locally handled or snoozed."
  (or (teams4e--handled-p chat)
      (teams4e--snoozed-p chat)))

(defun teams4e--last-message (chat)
  "Return CHAT's last message preview object."
  (teams4e--get chat 'lastMessagePreview))

(defun teams4e--last-message-date-time (chat)
  "Return CHAT's last-message timestamp, without using chat metadata time.

Calendar and membership changes can update a chat independently of message
activity.  Message-oriented views therefore use only the preview timestamp."
  (let ((message (teams4e--last-message chat)))
    (or (teams4e--get message 'createdDateTime)
        (teams4e--get message 'lastModifiedDateTime))))

(defun teams4e--chat-has-last-message-p (chat)
  "Return non-nil when CHAT has a complete last-message preview.

Graph returns a preview id and creation time for chats with messages.  Requiring
both keeps calendar-created meeting stubs out of message-oriented views even
when chat metadata itself has a recent update time."
  (and (stringp (teams4e--dig chat 'lastMessagePreview 'id))
       (stringp (teams4e--last-message-date-time chat))))

(defun teams4e--last-message-marker (chat)
  "Return CHAT's stable last-message marker, or nil without a real message."
  (when (teams4e--chat-has-last-message-p chat)
    (or (teams4e--dig chat 'lastMessagePreview 'id)
        (teams4e--last-message-date-time chat))))

(defun teams4e--mentioned-user-p (message)
  "Return non-nil when MESSAGE explicitly mentions the connected user."
  (seq-some
   (lambda (mention)
     (let ((user-id (teams4e--dig mention 'mentioned 'user 'id))
           (text (or (teams4e--get mention 'mentionText) "")))
       (or (and (stringp user-id)
                (stringp teams4e--connected-user-id)
                (equal user-id teams4e--connected-user-id))
           (and (stringp teams4e--connected-as)
                (string-match-p
                 (regexp-quote teams4e--connected-as) text)))))
   (teams4e--get message 'mentions)))

(defun teams4e--reply-to-own-p (message)
  "Return non-nil when MESSAGE quotes a message sent by the connected user."
  (when-let ((reference (teams4e--message-reference message)))
    (let ((sender-id (teams4e--dig reference 'messageSender 'user 'id))
          (sender-name
           (teams4e--dig reference 'messageSender 'user 'displayName)))
      (or (and (stringp sender-id)
               (stringp teams4e--connected-user-id)
               (equal sender-id teams4e--connected-user-id))
          (and (stringp sender-name)
               (stringp teams4e--connected-as)
               (string-equal sender-name teams4e--connected-as))))))

(defun teams4e--important-p (message)
  "Return non-nil when MESSAGE has high or urgent Graph importance."
  (member (downcase (or (teams4e--get message 'importance) "normal"))
          '("high" "urgent")))

(defun teams4e--attention-p (chat)
  "Return non-nil when CHAT has an unread, mention, reply, or priority signal."
  (let ((message (teams4e--last-message chat)))
    (or (teams4e--unread-p chat)
        (teams4e--mentioned-user-p message)
        (teams4e--reply-to-own-p message)
        (teams4e--important-p message))))

(defun teams4e--message-own-p (message)
  "Return non-nil when MESSAGE was sent by the connected account."
  (let ((sender-id (teams4e--dig message 'from 'user 'id))
        (sender-name (teams4e--message-sender message)))
    (or (and (stringp sender-id)
             (stringp teams4e--connected-user-id)
             (equal sender-id teams4e--connected-user-id))
        (and (stringp teams4e--connected-as)
             (stringp sender-name)
             (string-equal sender-name teams4e--connected-as)))))

(defun teams4e--chat-members (chat)
  "Return cached members for CHAT."
  (let ((members
         (gethash (teams4e--chat-id chat)
                  teams4e--member-cache)))
    (unless (eq members teams4e--no-members) members)))

(defun teams4e--member-names (chat)
  "Return names of CHAT members other than the connected account."
  (let* ((members (teams4e--chat-members chat))
         (connected-email (and teams4e--connected-as
                               (downcase teams4e--connected-as)))
         (connected-id teams4e--connected-user-id)
         (others
          (seq-filter
           (lambda (member)
             (let ((user-id (teams4e--get member 'userId))
                   (email (teams4e--get member 'email)))
               (not
                (or (and (stringp connected-id)
                         (stringp user-id)
                         (string-equal connected-id user-id))
                    (and (stringp connected-email)
                         (stringp email)
                         (string-equal connected-email
                                       (downcase email)))))))
           members))
         (selected (if (or (stringp connected-id)
                           (stringp connected-email))
                       others
                     members)))
    (delq nil
          (mapcar (lambda (member)
                    (or (teams4e--get member 'displayName)
                        (teams4e--get member 'email)))
                  selected))))

(defun teams4e--meeting-chat-p (chat)
  "Return non-nil when CHAT represents a Teams meeting conversation."
  (equal (teams4e--get chat 'chatType) "meeting"))

(defun teams4e--message-less-meeting-p (chat)
  "Return non-nil when meeting CHAT has no usable message preview."
  (and (teams4e--meeting-chat-p chat)
       (not (teams4e--chat-has-last-message-p chat))))

(defun teams4e--meeting-context-args (chat)
  "Return backend arguments used to resolve metadata for meeting CHAT."
  (list "teams" "meeting" "context"
        "--chatId" (teams4e--chat-id chat)))

(defun teams4e--apply-meeting-context (chat context)
  "Attach CONTEXT to meeting CHAT and update its member cache."
  (let* ((cell (assq 'meetingContext chat))
         (existing (and cell (cdr cell)))
         (target (or existing context)))
    (when existing
      (dolist (entry context)
        (if-let ((old (assq (car entry) existing)))
            (setcdr old (cdr entry))
          (push (cons (car entry) (cdr entry)) existing)))
      (setq target existing))
    (if cell
        (setcdr cell target)
      ;; CHAT is shared with the inbox.  Add the new key destructively so the
      ;; reader and capture callbacks see it through their existing reference.
      (setcdr chat (cons (cons 'meetingContext target) (cdr chat)))))
  (let ((target (teams4e--get chat 'meetingContext)))
    (if-let ((cell (assq 'teams4eFetchedAt target)))
        (setcdr cell (float-time))
      (setcdr target
              (cons (cons 'teams4eFetchedAt (float-time)) (cdr target)))))
  (when (teams4e--get context 'membersLoaded)
    (let ((members (teams4e--get context 'members)))
      (puthash (teams4e--chat-id chat)
               (or members teams4e--no-members)
               teams4e--member-cache)))
  (teams4e--get chat 'meetingContext))

(defun teams4e--discard-meeting-contexts ()
  "Discard in-memory calendar attachments before an explicit refresh."
  (dolist (chat teams4e--chats)
    (when-let ((cell (assq 'meetingContext (cdr chat))))
      (setcdr chat (delq cell (cdr chat))))))

(defun teams4e--fetch-meeting-context
    (chat callback &optional error-callback)
  "Fetch meeting CHAT metadata, then invoke CALLBACK with its context.

The context combines calendar start/end data and chat participants.  Calendar
permission failures are returned by the backend as `eventError' while member
data remains usable.  ERROR-CALLBACK handles failures of the whole operation."
  (if (or (not (teams4e--meeting-chat-p chat))
          teams4e-offline-mode)
      (progn
        (funcall callback (teams4e--get chat 'meetingContext))
        nil)
    (teams4e--run-json
     (teams4e--meeting-context-args chat)
     (lambda (context)
       (teams4e--apply-meeting-context chat context)
       (funcall callback context))
     error-callback)))

(defun teams4e--meeting-members (chat)
  "Return all known member records for meeting CHAT."
  (or (teams4e--get (teams4e--get chat 'meetingContext) 'members)
      (teams4e--chat-members chat)))

(defun teams4e--meeting-participant-names (chat)
  "Return de-duplicated participant names for meeting CHAT."
  (let* ((context (teams4e--get chat 'meetingContext))
         (event (teams4e--get context 'event))
         (members
          (delq nil
                (mapcar
                 (lambda (member)
                   (or (teams4e--get member 'displayName)
                       (teams4e--get member 'email)))
                 (teams4e--meeting-members chat))))
         (organizer
          (or (teams4e--dig event 'organizer 'emailAddress 'name)
              (teams4e--dig context
                             'onlineMeetingInfo 'organizer 'user 'displayName)
              (teams4e--dig chat
                             'onlineMeetingInfo 'organizer 'user 'displayName)
              (teams4e--dig chat 'onlineMeetingInfo 'organizer 'displayName)))
         (attendees
          (delq nil
                (mapcar
                 (lambda (attendee)
                   (teams4e--dig attendee 'emailAddress 'name))
                 (teams4e--get event 'attendees)))))
    (seq-uniq (append members (and organizer (list organizer)) attendees)
              #'string-equal)))

(defun teams4e--chat-label (chat)
  "Return the best available human-readable label for CHAT."
  (let ((topic (teams4e--get chat 'topic))
        (members (teams4e--member-names chat)))
    (cond
     ((and (stringp topic) (not (string-empty-p (string-trim topic))))
      (string-trim topic))
     (members (string-join members ", "))
     ((equal (teams4e--get chat 'chatType) "meeting") "Meeting chat")
     ((equal (teams4e--get chat 'chatType) "group") "Group chat")
     (t "One-to-one chat"))))

(defun teams4e--chat-type-key (chat)
  "Return a normalized display type symbol for CHAT."
  (pcase (teams4e--get chat 'chatType)
    ("oneOnOne" 'direct)
    ("group" 'group)
    ("meeting" 'meeting)
    ("channel" 'channel)
    (_ (if (teams4e--get chat 'channelIdentity) 'channel 'other))))

(defun teams4e--chat-type-label (chat)
  "Return a compact aligned type label for CHAT."
  (pcase (teams4e--chat-type-key chat)
    ('direct "Direct")
    ('group "Group")
    ('meeting "Meeting")
    ('channel "Channel")
    (_ "Other")))

(defun teams4e--chat-type-face (chat)
  "Return the semantic face used for CHAT's type label."
  (pcase (teams4e--chat-type-key chat)
    ('direct 'teams4e-type-direct)
    ('group 'teams4e-type-group)
    ('meeting 'teams4e-type-meeting)
    ('channel 'teams4e-type-channel)))

(defun teams4e--row-face (unread &optional additional-face)
  "Combine UNREAD emphasis with ADDITIONAL-FACE."
  (delq nil (list (and unread 'teams4e-unread) additional-face)))

(defun teams4e--chat-preview (chat)
  "Return a compact sender and message preview for CHAT."
  (let* ((preview (teams4e--get chat 'lastMessagePreview))
         (sender (and preview (teams4e--message-sender preview)))
         (body (and preview
                    (teams4e--message-body
                     preview (when (teams4e--dig preview 'eventDetail 'members)
                               (teams4e--reactor-index (list preview) chat)))))
         (body (and body (replace-regexp-in-string "[\n\r\t ]+" " " body))))
    (cond
     ((and (stringp body) (not (string-empty-p body)))
      (truncate-string-to-width
       (if (and sender (not (equal sender "Teams")))
           (format "%s: %s" sender body)
         body)
       72 nil nil "..."))
     (t ""))))

(defun teams4e--chat-choice (chat)
  "Return a unique completion candidate for CHAT."
  (format "%s  [%s]  %s"
          (teams4e--chat-label chat)
          (teams4e--short-id chat)
          (teams4e--format-date
           (teams4e--get chat 'lastUpdatedDateTime))))

(defun teams4e--chat-updated-p (left right)
  "Return non-nil when LEFT's last message is newer than RIGHT's.

Rows without a message sort after rows with one.  Chat ids break equal-time
ties so asynchronous enrichment cannot make rows jump unpredictably."
  (let ((left-time (teams4e--last-message-date-time left))
        (right-time (teams4e--last-message-date-time right)))
    (cond
     ((and left-time right-time)
      (if (equal left-time right-time)
          (string< (teams4e--chat-id left) (teams4e--chat-id right))
        (string> left-time right-time)))
     (left-time t)
     (right-time nil)
     (t (string< (teams4e--chat-id left) (teams4e--chat-id right))))))

(defun teams4e--parse-message-time (value)
  "Parse Graph timestamp VALUE without discarding fractional seconds."
  (when (stringp value)
    (condition-case nil
        (if (string-match
             (concat "\\`\\(.*T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]\\)"
                     "\\.\\([0-9]+\\)"
                     "\\([zZ]\\|[+-][0-9][0-9]:[0-9][0-9]\\)\\'")
             value)
            (let ((base (concat (match-string 1 value)
                                (match-string 3 value)))
                  (fraction (match-string 2 value)))
              (time-add
               (date-to-time base)
               (seconds-to-time
                (string-to-number (concat "0." fraction)))))
          (date-to-time value))
      (error nil))))

(defun teams4e--message-older-p (left right)
  "Return non-nil when LEFT was created before RIGHT.

Compare absolute instants rather than timestamp text, then use the Graph
message ID as a deterministic tie-breaker."
  (let* ((left-value (or (teams4e--get left 'createdDateTime) ""))
         (right-value (or (teams4e--get right 'createdDateTime) ""))
         (left-time (teams4e--parse-message-time left-value))
         (right-time (teams4e--parse-message-time right-value))
         (left-id (or (teams4e--get left 'id) ""))
         (right-id (or (teams4e--get right 'id) "")))
    (cond
     ((and left-time right-time)
      (or (time-less-p left-time right-time)
          (and (time-equal-p left-time right-time)
               (string< left-id right-id))))
     (left-time t)
     (right-time nil)
     ((not (equal left-value right-value))
      (string< left-value right-value))
     (t (string< left-id right-id)))))

(defun teams4e--normalize-messages (messages)
  "Return MESSAGES chronological and deduplicated by Graph message ID."
  (let ((seen (make-hash-table :test #'equal))
        unique)
    (dolist (message messages)
      (let ((id (teams4e--get message 'id)))
        (when (or (not (stringp id))
                  (not (gethash id seen)))
          (when (stringp id) (puthash id t seen))
          (push message unique))))
    (sort (nreverse unique) #'teams4e--message-older-p)))

(defun teams4e--effective-message-order ()
  "Return the effective visual order for the current transcript buffer."
  (if (memq teams4e--message-order '(oldest-first newest-first))
      teams4e--message-order
    teams4e-message-order))

(defun teams4e--messages-for-display (messages)
  "Return MESSAGES in the current transcript's visual order.

The canonical list is never mutated because export and capture require
chronological input."
  (if (eq (teams4e--effective-message-order) 'newest-first)
      (reverse (copy-sequence messages))
    messages))

(defun teams4e--message-order-label ()
  "Return a concise label for the current transcript's visual order."
  (if (eq (teams4e--effective-message-order) 'newest-first)
      "newest first"
    "oldest first"))

(defun teams4e-toggle-message-order ()
  "Toggle visual message order in the current chat or channel transcript."
  (interactive)
  (unless (or (derived-mode-p 'teams4e-chat-mode)
              (derived-mode-p 'teams4e-channel-thread-mode))
    (user-error "Open a Teams transcript first"))
  (setq-local
   teams4e--message-order
   (if (eq (teams4e--effective-message-order) 'oldest-first)
       'newest-first
     'oldest-first))
  (if (derived-mode-p 'teams4e-chat-mode)
      (teams4e--render-chat t)
    (teams4e--render-channel-thread t))
  (message "Teams transcript order: %s"
           (teams4e--message-order-label)))

(defun teams4e--unread-p (chat)
  "Return non-nil when CHAT's last real message is newer than its read marker."
  (let* ((chat-id (teams4e--chat-id chat))
         (override (gethash chat-id teams4e--read-overrides))
         (marker (teams4e--last-message-marker chat))
         (message-time (teams4e--last-message-date-time chat))
         (read (teams4e--dig chat 'viewpoint 'lastMessageReadDateTime)))
    (when (and override (not (equal (cdr override) marker)))
      (remhash chat-id teams4e--read-overrides)
      (setq override nil))
    (pcase (car-safe override)
      ('read nil)
      ('unread t)
      (_ (and marker
              (stringp message-time)
              (or (not (stringp read))
                  (string< read message-time)))))))

(defun teams4e--capture-send-read-state (chat)
  "Return CHAT's ID and current read state for one outgoing message."
  (when-let ((chat-id (teams4e--chat-id chat)))
    (cons chat-id
          (list :marker (teams4e--last-message-marker chat)
                :state (if (teams4e--unread-p chat) 'unread 'read)))))

(defun teams4e--apply-pending-send-read-state (chat)
  "Preserve CHAT's pre-send read state when its outgoing message appears."
  (when-let* ((chat-id (teams4e--chat-id chat))
              (pending (gethash chat-id teams4e--pending-send-read-states))
              (new-marker (teams4e--last-message-marker chat)))
    (unless (equal new-marker (plist-get pending :marker))
      (remhash chat-id teams4e--pending-send-read-states)
      (when (teams4e--message-own-p (teams4e--last-message chat))
        (puthash chat-id
                 (cons (plist-get pending :state) new-marker)
                 teams4e--read-overrides)))))

(defun teams4e--status-request (callback &optional error-callback)
  "Fetch shared OAuth status and invoke CALLBACK with it.

ERROR-CALLBACK, when non-nil, handles backend failures."
  (teams4e--run-json
   '("status")
   (lambda (status)
     (setq teams4e--connected-as
           (and (listp status) (teams4e--get status 'connectedAs))
           teams4e--connected-user-id
           (and (listp status) (teams4e--get status 'userId)))
     (funcall callback status))
   error-callback))

(defun teams4e--with-status (callback &optional unavailable-callback)
  "Invoke CALLBACK after ensuring shared M365 credentials are present.

When authentication is unavailable, invoke UNAVAILABLE-CALLBACK when non-nil
and leave CALLBACK untouched."
  (if (or teams4e-offline-mode teams4e--connected-as)
      (funcall callback)
    (teams4e--status-request
     (lambda (_status)
       (if teams4e--connected-as
           (funcall callback)
         (when unavailable-callback
           (funcall unavailable-callback))
         (message "Shared M365 OAuth is unavailable; run M-x teams4e-login")))
     (lambda (status detail)
       (when unavailable-callback
         (funcall unavailable-callback))
       (teams4e--report-error '("status") status detail)))))

(defun teams4e--require-online ()
  "Reject a server mutation while cache-only mode is active."
  (when teams4e-offline-mode
    (user-error "Teams is in offline cache mode; toggle it off to mutate server state")))

;;;###autoload
(defun teams4e-status ()
  "Show the Microsoft Graph token-provider status used by Teams."
  (interactive)
  (teams4e--status-request
   (lambda (status)
     (let ((buffer (get-buffer-create "*M365 Status*")))
       (with-current-buffer buffer
         (let ((inhibit-read-only t))
           (erase-buffer)
           (if (stringp status)
               (insert (format "Status: %s\n\nRun M-x teams4e-login to connect.\n"
                               status))
             (insert (format "Connection: %s\n"
                             (or (teams4e--get status 'connectionName) "default")))
             (insert (format "Account:    %s\n"
                             (or (teams4e--get status 'connectedAs) "unknown")))
             (insert (format "Auth type:  %s\n"
                             (or (teams4e--get status 'authType) "unknown")))
             (insert (format "Tenant:     %s\n"
                             (or (teams4e--get status 'appTenant) "unknown")))
             (insert (format "Graph token: %s\n"
                             (or (teams4e--get status 'graphTokenStatus)
                                 "unknown")))
             (if (equal (teams4e--get status 'authType) "MockTenant")
                 (insert (format "Mock state: %s\n"
                                 (or (teams4e--get status 'mockStateFile)
                                     "unknown")))
               (insert (format "Credentials: %s\n"
                               (or (teams4e--get status 'credentialFile)
                                   "unknown")))))
           (special-mode)))
       (pop-to-buffer buffer)))))

;;;###autoload
(defun teams4e-login ()
  "Run the configured Graph credential bootstrap in a comint buffer."
  (interactive)
  (let* ((program (teams4e--executable))
         (buffer (get-buffer-create "*M365 Login*"))
         (args '("login"))
         (process-environment (copy-sequence process-environment)))
    (teams4e--configure-process-environment)
    (setenv "PATH" (concat (file-name-directory program) path-separator
                            (or (getenv "PATH") "")))
    (when-let ((old-process (get-buffer-process buffer)))
      (unless (yes-or-no-p "Replace the active m365 login process? ")
        (user-error "Login left running"))
      (delete-process old-process))
    (with-current-buffer buffer
      (let ((inhibit-read-only t)) (erase-buffer)))
    (apply #'make-comint-in-buffer "M365 Login" buffer program nil args)
    (setq teams4e--connected-as nil
          teams4e--recent-chat-cache nil
          teams4e--chat-directory nil
          teams4e--chat-directory-account nil)
    (pop-to-buffer buffer)))

;;;###autoload
(defun teams4e-logout ()
  "Explain why teams4e cannot log out an externally owned OAuth identity."
  (interactive)
  (user-error
   (concat "teams4e consumes an external token provider and does not own "
           "its OAuth session; log out through that provider")))

(defun teams4e--chat-list-args ()
  "Return backend arguments for one bounded native inbox refresh."
  (if teams4e-offline-mode
      '("teams" "cache" "chat" "list")
    (list "teams" "chat" "list"
          "--metadataLimit"
          (number-to-string (max 1 teams4e-chat-metadata-limit)))))

(defun teams4e--meeting-link-signature (chat)
  "Return a stable event or join-link signature for meeting CHAT."
  (if-let ((event-id
            (or (teams4e--dig chat 'onlineMeetingInfo 'calendarEventId)
                (teams4e--dig chat 'meetingContext
                               'onlineMeetingInfo 'calendarEventId)
                (teams4e--dig chat 'meetingContext 'event 'id))))
      (concat "event:" event-id)
    (when-let ((join-url
                (or (teams4e--dig chat 'onlineMeetingInfo 'joinWebUrl)
                    (teams4e--dig chat 'meetingContext
                                   'onlineMeetingInfo 'joinWebUrl)
                    (teams4e--dig chat 'meetingContext
                                   'event 'onlineMeeting 'joinUrl))))
      (concat "join:"
              (string-remove-suffix
               "/" (downcase (string-trim join-url)))))))

(defun teams4e--reusable-meeting-context (old-chat new-chat)
  "Return OLD-CHAT context when it is still valid for NEW-CHAT."
  (let* ((context (teams4e--get old-chat 'meetingContext))
         (fetched-at (teams4e--get context 'teams4eFetchedAt))
         (old-link (teams4e--meeting-link-signature old-chat))
         (new-link (teams4e--meeting-link-signature new-chat)))
    (when (and (teams4e--get context 'event)
               (numberp fetched-at)
               (> teams4e-meeting-context-cache-seconds 0)
               (<= (- (float-time) fetched-at)
                   teams4e-meeting-context-cache-seconds)
               old-link new-link (string-equal old-link new-link))
      context)))

(defun teams4e--reuse-chat-object (old-chat new-chat)
  "Update canonical OLD-CHAT from NEW-CHAT and return the same object."
  (let ((context (teams4e--reusable-meeting-context old-chat new-chat)))
    (setcar old-chat (car new-chat))
    (setcdr old-chat (cdr new-chat))
    (when context
      (setcdr old-chat (cons (cons 'meetingContext context) (cdr old-chat))))
    (cons old-chat (and context t))))

(defun teams4e--normalize-chats (payload)
  "Normalize chat PAYLOAD, update member hints, and return sorted chats."
  (let ((old-by-id (make-hash-table :test #'equal))
        (reused-contexts 0)
        (chats (teams4e--payload-list payload)))
    (dolist (chat (append teams4e--chat-directory teams4e--chats))
      (when-let ((id (teams4e--chat-id chat)))
        (puthash id chat old-by-id)))
    (setq chats
          (mapcar
           (lambda (chat)
             (if-let ((old (gethash (teams4e--chat-id chat) old-by-id)))
                 (pcase-let ((`(,canonical . ,context-reused)
                              (teams4e--reuse-chat-object old chat)))
                   (when context-reused (cl-incf reused-contexts))
                   canonical)
               chat))
           chats))
    (dolist (chat chats)
      (teams4e--apply-pending-send-read-state chat)
      (when (teams4e--get chat 'membersLoaded)
        (let ((members (teams4e--get chat 'members)))
          (puthash (teams4e--chat-id chat)
                   (or members teams4e--no-members)
                   teams4e--member-cache))))
    (when (> reused-contexts 0)
      (teams4e--record-performance
       "Meeting context reuse" 0.0 :transport "emacs"
       :items reused-contexts))
    (sort chats #'teams4e--chat-updated-p)))

(defun teams4e--load-chats (callback &optional error-callback args)
  "Load recent Teams chats and invoke CALLBACK with the sorted result.

ERROR-CALLBACK receives backend status and detail.  Optional ARGS overrides the
normal online/offline command, principally for cache-first inbox opening."
  (teams4e--run-json
   (or args (teams4e--chat-list-args))
   (lambda (payload)
     (let* ((chats (teams4e--normalize-chats payload))
            (ids (mapcar #'teams4e--chat-id chats)))
       ;; A bounded recents response must not evict a sleeping conversation.
       ;; Reuse canonical cached rows rather than maintaining another inbox.
       (teams4e--load-state)
       (dolist (chat teams4e--chats)
         (when (and (gethash (teams4e--chat-id chat) teams4e--snoozed)
                    (not (member (teams4e--chat-id chat) ids)))
           (push chat chats)))
       (setq teams4e--chats (sort chats #'teams4e--chat-updated-p)))
     (funcall callback teams4e--chats))
   error-callback))

(defun teams4e--inbox-source-suffix ()
  "Return the transient cache/refresh label for the current inbox buffer."
  (concat
   (if (and (stringp teams4e--inbox-source-label)
            (not (string-empty-p teams4e--inbox-source-label)))
       (concat " - " teams4e--inbox-source-label)
     "")
   (if (> (hash-table-count teams4e--read-state-inflight) 0)
       " - syncing read state..."
     "")))

(defun teams4e--recent-buffer ()
  "Return the recent-chat buffer when it is live."
  (get-buffer teams4e--recent-buffer-name))

(defun teams4e--tabulated-goto-id (id)
  "Move point to tabulated-list row ID and return non-nil when found."
  (when id
    (goto-char (point-min))
    (while (and (not (equal id (tabulated-list-get-id)))
                (not (eobp)))
      (forward-line 1))
    (when (equal id (tabulated-list-get-id))
      (beginning-of-line)
      t)))

(defun teams4e--tabulated-goto-first-id ()
  "Move point to the first tabulated-list row and return its ID."
  (goto-char (point-min))
  (while (and (not (tabulated-list-get-id)) (not (eobp)))
    (forward-line 1))
  (when-let ((id (tabulated-list-get-id)))
    (beginning-of-line)
    id))

(defun teams4e--recent-index-window ()
  "Return a visible window showing the current Teams headers buffer."
  (and (derived-mode-p 'teams4e-recent-mode)
       (get-buffer-window (current-buffer) t)))

(defun teams4e--recent-selected-id ()
  "Return the chat ID selected in the visible headers window."
  (if-let ((window (teams4e--recent-index-window)))
      (with-selected-window window (tabulated-list-get-id))
    (tabulated-list-get-id)))

(defun teams4e--recent-restore-selection (chat-id)
  "Restore CHAT-ID in the visible headers window, falling back to its first row."
  (let ((restore
         (lambda ()
           (unless (and chat-id
                        (teams4e--tabulated-goto-id chat-id))
             (teams4e--tabulated-goto-first-id)))))
    (if-let ((window (teams4e--recent-index-window)))
        (with-selected-window window (funcall restore))
      (funcall restore))))

(defun teams4e--visible-chat-reader-window ()
  "Return the chat reader beside the current visible headers window."
  (when-let* ((index-window (teams4e--recent-index-window))
              (reader (get-buffer teams4e--read-buffer-name))
              (reader-window
               (get-buffer-window reader (window-frame index-window))))
    (when (with-current-buffer reader
            (derived-mode-p 'teams4e-chat-mode))
      reader-window)))

(defun teams4e--cancel-preview-timer ()
  "Cancel the current headers buffer's pending transcript preview."
  (when (timerp teams4e--preview-timer)
    (cancel-timer teams4e--preview-timer))
  (setq teams4e--preview-timer nil))

(defun teams4e--clear-chat-reader (reader)
  "Clear stale conversation state from visible chat READER."
  (with-current-buffer reader
    (teams4e--cancel-buffer-process)
    (setq teams4e--chat nil
          teams4e--messages nil
          teams4e--loaded-at nil
          teams4e--loaded-update nil
          teams4e--loaded-all nil
          teams4e--pending-message-id nil
          teams4e--meeting-context nil
          teams4e--automatic-preview-p nil
          header-line-format "No Teams chat selected")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert "No chats match the current inbox view.\n"))))

(defun teams4e--sync-visible-chat-reader ()
  "Make an existing chat reader match the visible headers selection.

Return non-nil when a linked reader exists, even when it already matches."
  (unless teams4e--inhibit-reader-follow
    (when-let ((reader-window (teams4e--visible-chat-reader-window)))
      (let* ((reader (window-buffer reader-window))
             (selected-id (teams4e--recent-selected-id))
             (reader-id
              (with-current-buffer reader
                (and teams4e--chat
                     (teams4e--chat-id teams4e--chat)))))
        (cond
         ((not selected-id)
          (when reader-id (teams4e--clear-chat-reader reader)))
         ((not (equal selected-id reader-id))
          (when-let ((chat (teams4e--find-chat selected-id)))
            (save-selected-window
              (teams4e-open-chat chat t)))))
        t))))

(defun teams4e--follow-selected-chat ()
  "Keep a visible reader synchronized, or schedule an opt-in first preview."
  (unless (or teams4e--inhibit-reader-follow
              (eq this-command 'teams4e-switch-to-buffer))
    (if (teams4e--sync-visible-chat-reader)
        (teams4e--cancel-preview-timer)
      (teams4e--schedule-preview))))

(defun teams4e--meeting-column-visible-p ()
  "Return non-nil when the active headers view is meeting-only."
  (and (fboundp 'teams4e--meeting-view-p)
       (teams4e--meeting-view-p)))

(defun teams4e--snoozed-column-visible-p ()
  "Return non-nil when the active headers view is snoozed-only."
  (and (fboundp 'teams4e--snoozed-view-p)
       (teams4e--snoozed-view-p)))

(defun teams4e--current-recent-format ()
  "Return the headers format appropriate for the active Teams view."
  (cond
   ((teams4e--meeting-column-visible-p) teams4e--meeting-recent-format)
   ((teams4e--snoozed-column-visible-p) teams4e--snoozed-recent-format)
   (t teams4e--recent-format)))

(defun teams4e--recent-columns (chat status)
  "Build the view-sensitive headers columns for CHAT with STATUS."
  (let* ((unread (teams4e--unread-p chat))
         (face (teams4e--row-face unread))
         (type-face
          (teams4e--row-face
           unread (teams4e--chat-type-face chat)))
         (date
          (propertize
           (teams4e--format-date
            (if (teams4e--snoozed-column-visible-p)
                (teams4e--snoozed-until chat)
              (teams4e--last-message-date-time chat))
            t)
           'face face))
         (type (propertize (teams4e--chat-type-label chat) 'face type-face
                           'teams4e-presence-chat (and (eq (teams4e--chat-type-key chat) 'direct)
                                                       (teams4e--chat-id chat))))
         (label (propertize (teams4e--chat-label chat) 'face face))
         (star (if (teams4e--favorite-p chat) "*" ""))
         (preview (propertize (teams4e--chat-preview chat) 'face face)))
    (if (teams4e--meeting-column-visible-p)
        (vector status
                (propertize (or (teams4e--meeting-schedule-label chat) "")
                            'face face)
                label
                (propertize (or (teams4e--meeting-row-state-label chat) "")
                            'face face)
                (propertize (or (teams4e--meeting-location-label chat) "")
                            'face face)
                star preview)
      (vector status date type label star preview))))

(defun teams4e--recent-entry (chat)
  "Build one tabulated-list entry for CHAT."
  (list (teams4e--chat-id chat)
        (teams4e--recent-columns chat "")))

(defun teams4e--print-recent-entry (id columns)
  "Print ID and COLUMNS with an alignment spacer at every column boundary."
  (let ((start (point))
        (x (max tabulated-list-padding 0)))
    (tabulated-list-print-entry id columns)
    (let ((end (1- (point))))
      (dotimes (index (1- (length tabulated-list-format)))
        (let* ((format (aref tabulated-list-format index))
               (padding (or (plist-get (nthcdr 3 format) :pad-right) 1))
               (column-start (text-property-any
                              start end 'tabulated-list-column-name (car format)))
               (column-end (and column-start
                                (next-single-property-change
                                 column-start 'tabulated-list-column-name nil end))))
          (setq x (+ x (nth 1 format) padding))
          ;; Emacs emits no alignment span when a label exactly fills its width.
          ;; Anchor the final separator even for full-width/truncated labels.
          (when (and column-end (> padding 0)
                     (eq (char-before column-end) ?\s))
            (put-text-property (1- column-end) column-end
                               'display `(space :align-to ,x))))))))

(defun teams4e--configure-recent-format ()
  "Install the current Teams inbox columns, including after a live reload."
  (setq-local tabulated-list-printer #'teams4e--print-recent-entry)
  (let ((format (teams4e--current-recent-format)))
    (unless (equal tabulated-list-format format)
      (setq tabulated-list-format (copy-sequence format))
      (tabulated-list-init-header))))

(defun teams4e--render-recent ()
  "Render cached chats in the current recent-chat buffer."
  (teams4e--cancel-recent-redraw)
  (let ((started (float-time))
        (selected (teams4e--recent-selected-id))
        (unread-count (seq-count #'teams4e--unread-p
                                 teams4e--chats)))
    (teams4e--configure-recent-format)
    (setq tabulated-list-entries
          (mapcar #'teams4e--recent-entry teams4e--chats)
          header-line-format
          (format "Teams inbox - %d unread%s%s"
                  unread-count
                  (if teams4e--connected-as
                      (format " - %s" teams4e--connected-as)
                    "")
                  (teams4e--inbox-source-suffix)))
    (tabulated-list-print t)
    (teams4e--recent-restore-selection selected)
    (teams4e--follow-selected-chat)
    (teams4e--record-performance
     "Inbox render" (* 1000.0 (- (float-time) started))
     :transport "emacs" :items (length teams4e--chats))))

(defun teams4e--cancel-recent-redraw ()
  "Cancel the current buffer's pending coalesced inbox redraw."
  (when (timerp teams4e--recent-redraw-timer)
    (cancel-timer teams4e--recent-redraw-timer))
  (setq teams4e--recent-redraw-timer nil))

(defun teams4e--schedule-visible-recent-refresh ()
  "Schedule one redraw for adjacent asynchronous metadata completions."
  (when-let ((buffer (teams4e--recent-buffer)))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'teams4e-recent-mode)
                 (not (timerp teams4e--recent-redraw-timer)))
        (setq teams4e--recent-redraw-timer
              (run-with-timer
               (max 0 teams4e-redraw-coalesce-delay) nil
               (lambda (target)
                 (when (buffer-live-p target)
                   (with-current-buffer target
                     (setq teams4e--recent-redraw-timer nil)
                     (when (derived-mode-p 'teams4e-recent-mode)
                       (teams4e--render-recent)))))
               buffer))))))

(defun teams4e--refresh-visible-recent ()
  "Refresh the recent-chat buffer after cached labels change."
  (when-let ((buffer (teams4e--recent-buffer)))
    (with-current-buffer buffer
      (when (derived-mode-p 'teams4e-recent-mode)
        (teams4e--render-recent)))))

(defun teams4e--addition-p (message)
  "Return non-nil for a membership addition with affected identities."
  (and (teams4e--dig message 'eventDetail 'members)
       (not (teams4e--get message 'deletedDateTime))
       (equal (teams4e--event-detail-type message) "membersAdded")))

(defun teams4e--missing-added-ids (message names)
  "Return IDs of added people in MESSAGE not yet resolved by NAMES."
  (cl-loop for member in (teams4e--payload-list (teams4e--dig message 'eventDetail 'members))
           for id = (teams4e--event-member-id member)
           when (and id (not (teams4e--event-member-name member names)))
           collect id))

(defun teams4e--addition-key (message)
  "Identify an addition even in a compact preview without a message ID."
  (or (teams4e--get message 'id)
      (teams4e--get message 'createdDateTime)
      (mapcar #'teams4e--event-member-id
              (teams4e--payload-list (teams4e--dig message 'eventDetail 'members)))))

(defun teams4e--refresh-member-notices (id members)
  "Redraw only if MEMBERS can identify someone in the current reader for ID."
  (when-let ((reader (get-buffer teams4e--read-buffer-name)))
    (with-current-buffer reader
      (when (and (derived-mode-p 'teams4e-chat-mode)
                 (equal id (teams4e--chat-id teams4e--chat))
                 teams4e--missing-added-members
                 (seq-some (lambda (member)
                             (member (teams4e--get member 'userId)
                                     teams4e--missing-added-members))
                           members))
        (if (teams4e--hidden-managed-reader-p)
            (setq teams4e--render-on-return t)
          (let ((status header-line-format))
            (teams4e--render-chat t)
            (setq header-line-format status)))))))

(defun teams4e--enrich-members (chats &optional reader-addition)
  "Batch roster lookups for unnamed CHATS and unresolved additions.
READER-ADDITION identifies the newest addition when called for one open chat."
  (let ((remaining (if teams4e-offline-mode 0 teams4e-member-enrichment-limit))
        ids)
    (while (and chats (> remaining 0))
      (let* ((chat (pop chats))
             (id (teams4e--chat-id chat))
             (topic (teams4e--get chat 'topic))
             (preview (teams4e--get chat 'lastMessagePreview))
             (addition (or reader-addition
                           (and (teams4e--addition-p preview)
                                (teams4e--missing-added-ids
                                 preview (teams4e--reactor-index (list preview) chat))
                                (teams4e--addition-key preview)))))
        (when (and id (not (gethash id teams4e--member-inflight))
                   (if addition
                       (not (equal addition (gethash id teams4e--member-event-checks)))
                     (and (not (gethash id teams4e--member-cache))
                          (or (not (stringp topic)) (string-blank-p topic)))))
          (when addition (puthash id addition teams4e--member-event-checks))
          (puthash id t teams4e--member-inflight)
          (push id ids)
          (cl-decf remaining))))
    (when ids
      (setq ids (nreverse ids))
      (let ((args
             (append
              (list "teams" "chat" "member" "batch"
                    "--memberConcurrency"
                    (number-to-string
                     (max 1 teams4e-member-enrichment-concurrency)))
              (apply #'append
                     (mapcar (lambda (id) (list "--chatId" id)) ids)))))
        (teams4e--run-json
         args
         (lambda (payload)
           (dolist (record (teams4e--payload-list payload))
             (let ((id (teams4e--get record 'chatId)))
               (when id
                 (when (teams4e--get record 'membersLoaded)
                   (let ((members (teams4e--get record 'members)))
                     (puthash id (or members teams4e--no-members)
                              teams4e--member-cache)
                     (teams4e--refresh-member-notices id members))))))
           (dolist (id ids) (remhash id teams4e--member-inflight))
           (teams4e--schedule-visible-recent-refresh))
         (lambda (_status _detail)
           ;; Member labels are optional; topic/type fallbacks remain usable.
           (dolist (id ids) (remhash id teams4e--member-inflight))))))))

(defun teams4e--meeting-event-id (chat)
  "Return CHAT's linked calendar event identifier, when available."
  (or (teams4e--dig chat 'onlineMeetingInfo 'calendarEventId)
      (teams4e--dig chat 'meetingContext 'onlineMeetingInfo 'calendarEventId)
      (teams4e--get (teams4e--meeting-event chat) 'id)))

(defun teams4e--meeting-event-batch-args (chats &optional upcoming)
  "Return one calendar request for CHATS, using a window when UPCOMING."
  (append
   (list
   "teams" "meeting" "event" "batch"
   "--meetings"
   (json-encode
    (mapcar
     (lambda (chat)
       (let ((event-id (teams4e--meeting-event-id chat)))
         (append `((chatId . ,(teams4e--chat-id chat)))
                 (and event-id `((eventId . ,event-id))))))
     chats))
   "--meetingConcurrency"
   (number-to-string
    (max 1 teams4e-meeting-enrichment-concurrency)))
   (when upcoming
     (list "--upcomingDays"
           (number-to-string (max 1 (min 60 teams4e-meeting-upcoming-days)))))))

(defun teams4e--meeting-enrichment-newer-p (left right)
  "Return non-nil when meeting LEFT should be enriched before RIGHT.

Message-less rows are calendar-created stubs and are prioritized only for the
explicit meeting-workspace fallback.  Within each class, recent chat metadata
wins without affecting visible message or meeting ordering."
  (let ((left-empty (teams4e--message-less-meeting-p left))
        (right-empty (teams4e--message-less-meeting-p right))
        (left-time
         (teams4e--parse-message-time
          (or (teams4e--get left 'lastUpdatedDateTime)
              (teams4e--get left 'createdDateTime))))
        (right-time
         (teams4e--parse-message-time
          (or (teams4e--get right 'lastUpdatedDateTime)
              (teams4e--get right 'createdDateTime)))))
    (cond
     ((not (eq (not left-empty) (not right-empty))) left-empty)
     ((and left-time right-time)
      (if (time-equal-p left-time right-time)
          (string< (teams4e--chat-id left) (teams4e--chat-id right))
        (time-less-p right-time left-time)))
     (left-time t)
     (right-time nil)
     (t (string< (teams4e--chat-id left) (teams4e--chat-id right))))))

(defun teams4e--cancel-meeting-enrichment-timeouts (ids)
  "Cancel enrichment timeout timers for meeting chat IDS."
  (dolist (id ids)
    (when-let ((timer (gethash id teams4e--meeting-enrichment-timeouts)))
      (cancel-timer timer)
      (remhash id teams4e--meeting-enrichment-timeouts))))

(defun teams4e--meeting-enrichment-timed-out (id)
  "Clear a stuck enrichment for meeting chat ID and show a retriable error."
  (remhash id teams4e--meeting-enrichment-timeouts)
  (when (gethash id teams4e--meeting-inflight)
    (remhash id teams4e--meeting-inflight)
    (when-let ((chat (teams4e--find-chat id)))
      (unless (teams4e--meeting-event chat)
        (teams4e--apply-meeting-context
         chat
         `((eventError
            . "Calendar enrichment timed out; press g to retry")))))
    (teams4e--schedule-visible-recent-refresh)))

(defun teams4e--schedule-meeting-enrichment-timeouts (ids)
  "Schedule timeout recovery for meeting enrichment of IDS."
  (let ((delay (max 30 teams4e-meeting-enrichment-timeout)))
    (dolist (id ids)
      (teams4e--cancel-meeting-enrichment-timeouts (list id))
      (puthash id
               (run-with-timer delay nil #'teams4e--meeting-enrichment-timed-out id)
               teams4e--meeting-enrichment-timeouts))))

(defun teams4e--enrich-meetings (chats &optional resolve-missing)
  "Resolve linked calendar events for a bounded subset of meeting CHATS.

Results are merged into the existing chat alists.  The inbox therefore has
one conversation representation even while meeting metadata arrives later.
When RESOLVE-MISSING is non-nil, the backend may first resolve an event ID
omitted by the chat-list response.  Explicit meeting views continue through
CHATS in bounded batches, without retrying the same row in one pass.
Upcoming views instead match all candidates in one near-term calendar lookup."
  (let* ((base-limit (max 0 teams4e-meeting-enrichment-limit))
         (upcoming (and resolve-missing
                        (fboundp 'teams4e--upcoming-view-p)
                        (teams4e--upcoming-view-p)))
         (candidates
          (seq-filter
           (lambda (chat)
             (let* ((id (teams4e--chat-id chat))
                    (context (teams4e--get chat 'meetingContext))
                    (error (teams4e--get context 'eventError)))
               (and id
                    (teams4e--meeting-chat-p chat)
                    (or resolve-missing
                        (teams4e--meeting-event-id chat))
                    (let* ((event (teams4e--get context 'event))
                           (boundary (or (teams4e--meeting-end-time chat)
                                         (teams4e--meeting-start-time chat))))
                      (or (not event)
                          (equal (teams4e--get event 'type) "seriesMaster")
                          (and (teams4e--get event 'seriesMasterId)
                               boundary
                               (not (time-less-p (current-time) boundary)))))
                    (or (not error)
                        (teams4e--calendar-error-retriable-p error))
                    (not (and upcoming (not error)
                              (equal (teams4e--get context 'upcomingWindowDays)
                                     (max 1 (min 60 teams4e-meeting-upcoming-days)))
                              (< (- (float-time)
                                    (or (teams4e--get context 'teams4eFetchedAt) 0))
                                 teams4e-meeting-context-cache-seconds)))
                    (not (gethash id teams4e--meeting-inflight)))))
           chats))
         (limit (cond
                 ((zerop base-limit) 0)
                 (upcoming (length candidates))
                 (resolve-missing (min base-limit (length candidates)))
                 (t base-limit)))
         (selected
          (seq-take
           (if resolve-missing
               (sort candidates #'teams4e--meeting-enrichment-newer-p)
             candidates)
           limit))
         (ids (mapcar #'teams4e--chat-id selected)))
    (when (and ids (not teams4e-offline-mode))
      (dolist (id ids) (puthash id t teams4e--meeting-inflight))
      (teams4e--schedule-meeting-enrichment-timeouts ids)
      (when resolve-missing
        (teams4e--refresh-visible-recent))
      (let ((args (teams4e--meeting-event-batch-args selected upcoming)))
        (teams4e--run-json
         args
         (lambda (payload)
           (teams4e--cancel-meeting-enrichment-timeouts ids)
           (dolist (record (teams4e--payload-list payload))
             (when-let* ((id (teams4e--get record 'chatId))
                         (chat (teams4e--find-chat id)))
               (remhash id teams4e--meeting-inflight)
               (teams4e--apply-meeting-context chat record)))
           (dolist (id ids) (remhash id teams4e--meeting-inflight))
           (teams4e--schedule-visible-recent-refresh)
           (when (and resolve-missing (not upcoming)
                      (fboundp 'teams4e--meeting-view-p)
                      (teams4e--meeting-view-p))
             ;; Consume this pass's remaining rows, never retry its failures.
             (teams4e--enrich-meetings
              (seq-difference chats selected #'eq) t)))
         (lambda (status detail)
           ;; Calendar permission is optional; chat and member data stay useful,
           ;; but meeting views must explain why their calendar fields are empty.
           (teams4e--cancel-meeting-enrichment-timeouts ids)
           (dolist (id ids)
             (remhash id teams4e--meeting-inflight)
             (when-let ((chat (teams4e--find-chat id)))
               (teams4e--apply-meeting-context
                chat
                `((eventError
                   . ,(format
                       "Calendar metadata request failed (%s): %s"
                       status
                       (truncate-string-to-width
                        (string-trim
                         (teams4e--redacted-detail args (or detail "")))
                        500 nil nil t)))))))
           (teams4e--report-error args status detail)
           (teams4e--schedule-visible-recent-refresh)))))))

(defvar teams4e-recent-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'teams4e-recent-open)
    (define-key map (kbd "l") #'teams4e-recent-open)
    (define-key map (kbd "y") #'teams4e-select-preview)
    (define-key map (kbd "j") #'teams4e-recent-next)
    (define-key map (kbd "n") #'teams4e-recent-next)
    (define-key map (kbd "k") #'teams4e-recent-previous)
    (define-key map (kbd "p") #'teams4e-recent-previous)
    (define-key map (kbd "]") #'teams4e-recent-next-unread)
    (define-key map (kbd "[") #'teams4e-recent-previous-unread)
    (define-key map (kbd "g") #'teams4e-recent-refresh)
    (define-key map (kbd "c") #'teams4e-send)
    (define-key map (kbd "i") #'teams4e-mark-read-later)
    (define-key map (kbd "C") #'teams4e-send)
    (define-key map (kbd "r") #'teams4e-mark-read-later)
    (define-key map (kbd "R") #'teams4e-reply)
    (define-key map (kbd "o") #'teams4e-open-in-app)
    (define-key map (kbd "O") #'teams4e-open-in-browser)
    (define-key map (kbd "*") #'teams4e-toggle-favorite)
    (define-key map (kbd "M-u") #'teams4e-mark-unread)
    (define-key map (kbd "I") #'teams4e-mark-read-later)
    (define-key map (kbd "M") #'teams4e-find-chat)
    (define-key map (kbd "N") #'teams4e-new-chat)
    (define-key map (kbd "T") #'teams4e-toggle-visible-selections)
    (define-key map (kbd "X") #'teams4e-bulk-action)
    (define-key map (kbd "E") #'teams4e-export-thread)
    (define-key map (kbd "Y") #'teams4e-copy-thread-markdown)
    (define-key map (kbd "J") #'teams4e-preview-scroll-down)
    (define-key map (kbd "K") #'teams4e-preview-scroll-up)
    (define-key map (kbd "U") #'teams-unread-filter)
    (define-key map (kbd "F") #'teams-unread-filter)
    (define-key map (kbd "z") #'teams4e-snooze-quick)
    (define-key map (kbd "Z") #'teams4e-snooze)
    (define-key map (kbd "C-+") #'teams4e-index-grow)
    (define-key map (kbd "C-=") #'teams4e-index-grow)
    (define-key map (kbd "C--") #'teams4e-index-shrink)
    (define-key map (kbd "q") #'teams4e-quit)
    map)
  "Keymap for `teams4e-recent-mode'.")

(define-derived-mode teams4e-recent-mode tabulated-list-mode "Teams-Recent"
  "Major mode for recent Microsoft Teams chats."
  (setq tabulated-list-format
        (copy-sequence (teams4e--current-recent-format)))
  (setq tabulated-list-padding 1
        tabulated-list-sort-key nil
        bidi-paragraph-direction 'left-to-right)
  (add-hook 'kill-buffer-hook #'teams4e--cancel-buffer-process nil t)
  (add-hook 'kill-buffer-hook #'teams4e--cancel-recent-redraw nil t)
  (add-hook 'post-command-hook #'teams4e--follow-selected-chat nil t)
  (tabulated-list-init-header))

;;;###autoload
(defun teams4e--start-live-inbox-refresh (buffer cached-shown)
  "Refresh BUFFER from Graph, retaining cached rows when CACHED-SHOWN is set."
  (teams4e--with-status
   (lambda ()
     (when (buffer-live-p buffer)
       (with-current-buffer buffer
         (setq teams4e--inbox-source-label
               (and cached-shown "cached, refreshing"))
         (teams4e--cancel-process teams4e--process)
         (setq
          teams4e--process
          (teams4e--load-chats
           (lambda (chats)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq teams4e--process nil
                       teams4e--inbox-source-label nil)
                 (teams4e--render-recent)
                 (teams4e--schedule-preview)))
             (teams4e--enrich-members chats)
             (when (and (fboundp 'teams4e--meeting-view-p)
                        (teams4e--meeting-view-p))
               (teams4e--enrich-meetings chats t)))
           (lambda (status detail)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq teams4e--process nil
                       teams4e--inbox-source-label
                       (if cached-shown
                           "cached; live refresh failed"
                         "load failed - see *M365 Errors*"))
                 (if cached-shown
                     (teams4e--render-recent)
                   (setq header-line-format
                         "Teams inbox load failed - see *M365 Errors*"))))
             (teams4e--report-error
              (teams4e--chat-list-args) status detail)))))))
   (lambda ()
     (when (buffer-live-p buffer)
       (with-current-buffer buffer
         (setq teams4e--process nil
               teams4e--inbox-source-label "logged out")
         (if cached-shown
             (teams4e--render-recent)
           (setq header-line-format
                 "Teams logged out - run M-x teams4e-login")))))))

(defun teams4e--start-cache-first-inbox-load (buffer)
  "Render BUFFER from the existing SQLite cache, then refresh it from Graph."
  (with-current-buffer buffer
    (teams4e--cancel-process teams4e--process)
    (setq teams4e--inbox-source-label "loading cache"
          teams4e--process
          (teams4e--run-json
           '("teams" "cache" "chat" "list")
           (lambda (payload)
             (let ((cached (teams4e--normalize-chats payload)))
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (setq teams4e--process nil)
                   (when cached
                     (setq teams4e--chats cached
                           teams4e--inbox-source-label
                           "cached, refreshing")
                     (teams4e--render-recent)))
                 (teams4e--start-live-inbox-refresh
                  buffer (not (null cached))))))
           (lambda (_status _detail)
             ;; A missing or corrupt cache must not block a normal live inbox.
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq teams4e--process nil
                       teams4e--inbox-source-label nil))
               (teams4e--start-live-inbox-refresh buffer nil)))))))

;;;###autoload
(defun teams4e-recent ()
  "Open a native recent-chat inbox backed by Microsoft Graph."
  (interactive)
  (require 'teams4e-advanced)
  (teams4e--load-state)
  (let* ((existing (get-buffer teams4e--recent-buffer-name))
         (buffer (get-buffer-create teams4e--recent-buffer-name)))
    (unless existing
      (teams4e--ensure-active-view)
      (setq teams4e--active-query nil
            teams4e--active-filter-name nil))
    (pop-to-buffer buffer)
    (unless (derived-mode-p 'teams4e-recent-mode)
      (teams4e-recent-mode))
    (setq header-line-format "Loading Teams chats..."
          teams4e--inbox-source-label nil)
    (cond
     (teams4e-offline-mode
      (with-current-buffer buffer
        (setq teams4e--process
              (teams4e--load-chats
               (lambda (_chats)
                 (when (buffer-live-p buffer)
                   (with-current-buffer buffer
                     (setq teams4e--process nil
                           teams4e--inbox-source-label "offline cache")
                     (teams4e--render-recent))))))))
     (teams4e-cache-first
      (teams4e--start-cache-first-inbox-load buffer))
     (t
      (teams4e--start-live-inbox-refresh buffer nil)))))

(defvar teams4e--resume-layouts (make-hash-table :test #'eq :weakness 'key)
  "Last Teams window layout in each live frame, without another data cache.")

(defun teams4e--workspace-buffer-p (buffer)
  "Return non-nil for a live Teams UI BUFFER, including Org/Markdown drafts."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (or (bound-and-true-p teams4e-compose-edit-mode)
             (derived-mode-p
              'teams4e-recent-mode 'teams4e-read-mode 'teams4e-compose-mode
              'teams4e-search-mode 'teams4e-channel-index-mode
              'teams4e-channel-thread-mode 'teams4e-availability-mode)))))

(defun teams4e--draft-buffer-p (buffer)
  "Return non-nil for a live Teams composer BUFFER."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (or (bound-and-true-p teams4e-compose-edit-mode)
             (derived-mode-p 'teams4e-compose-mode)))))

(defun teams4e--remember-workspace ()
  "Remember the selected Teams layout before a command can leave it."
  (when (and (eq (current-buffer) (window-buffer (selected-window)))
             (teams4e--workspace-buffer-p (current-buffer)))
    (puthash (selected-frame)
             (list (current-window-configuration)
                   (mapcar #'window-buffer (window-list nil 'no-minibuf)))
             teams4e--resume-layouts)))

(defun teams4e--track-workspace ()
  "Install inexpensive, buffer-local Teams layout tracking."
  (add-hook 'pre-command-hook #'teams4e--remember-workspace nil t)
  (add-hook 'window-configuration-change-hook
            #'teams4e--remember-workspace nil t))

(dolist (hook '(teams4e-recent-mode-hook teams4e-chat-mode-hook
                teams4e-compose-mode-hook teams4e-search-mode-hook
                teams4e-channel-index-mode-hook teams4e-channel-thread-mode-hook
                teams4e-availability-mode-hook))
  (add-hook hook #'teams4e--track-workspace))

(defun teams4e--refresh-resumed-buffer ()
  "Explicitly refresh the resumed view without replacing a draft."
  (cond
   ((teams4e--draft-buffer-p (current-buffer))
    (save-window-excursion
      (if-let ((headers (get-buffer teams4e--recent-buffer-name)))
          (with-current-buffer headers (teams4e-recent-refresh))
        (teams4e-recent))))
   ((derived-mode-p 'teams4e-availability-mode)
    (call-interactively #'teams4e-availability-refresh))
   ((derived-mode-p 'teams4e-search-mode)
    (call-interactively #'teams4e-search-refresh))
   (t
    (require 'teams4e-advanced)
    (teams4e--refresh-current-view))))

;;;###autoload
(defun teams4e-switch-to-buffer (&optional refresh)
  "Resume Teams without fetching data; with prefix REFRESH, refresh the view.
An unfinished composer takes precedence; otherwise return to the most recently
used Teams UI buffer.  Restore its saved reading layout when still valid.
With no surviving Teams buffers, open the inbox normally.  A prefix in a
composer refreshes the inbox without replacing or sending the draft."
  (interactive "P")
  (let* ((buffers (buffer-list (selected-frame)))
         (buffer (or (seq-find #'teams4e--draft-buffer-p buffers)
                     (seq-find #'teams4e--workspace-buffer-p buffers)))
         (frame (selected-frame))
         (layout (gethash frame teams4e--resume-layouts))
         (teams4e--inhibit-reader-follow t))
    (if (not buffer)
        (teams4e-inbox)
      (unless (teams4e--workspace-buffer-p (current-buffer))
        (puthash frame (current-window-configuration)
                 teams4e--window-configurations))
      (let ((window (get-buffer-window buffer frame)))
        (cond
         ((window-live-p window) (select-window window))
         ((and (window-configuration-p (car layout))
               (eq frame (window-configuration-frame (car layout)))
               (memq buffer (cadr layout))
               (seq-every-p #'buffer-live-p (cadr layout)))
          (set-window-configuration (car layout))
          (when-let ((restored (get-buffer-window buffer frame)))
            (select-window restored)))
         (t (pop-to-buffer buffer))))
      (when (derived-mode-p 'teams4e-recent-mode)
        (teams4e--cancel-preview-timer))
      (when refresh (teams4e--refresh-resumed-buffer))
      (teams4e--remember-workspace))))

;;;###autoload
(defun teams4e-inbox ()
  "Open the Teams inbox, saving the current frame layout for `q'."
  (interactive)
  (unless (derived-mode-p 'teams4e-recent-mode
                          'teams4e-chat-mode
                          'teams4e-search-mode
                          'teams4e-channel-index-mode
                          'teams4e-channel-thread-mode)
    (puthash (selected-frame) (current-window-configuration)
             teams4e--window-configurations))
  (teams4e-recent)
  (when (fboundp 'teams4e-evil-refresh-bookmark-bindings)
    (teams4e-evil-refresh-bookmark-bindings))
  (delete-other-windows))

(defun teams4e--cancel-frame-preview-timers (frame)
  "Cancel pending Teams preview timers visible on FRAME."
  (dolist (window (window-list frame 'no-minibuf))
    (with-current-buffer (window-buffer window)
      (when (and (local-variable-p 'teams4e--preview-timer)
                 (timerp teams4e--preview-timer))
        (cancel-timer teams4e--preview-timer)
        (setq teams4e--preview-timer nil)))))

(defun teams4e-quit ()
  "Leave Teams without deleting the current Emacs frame."
  (interactive)
  (let* ((frame (selected-frame))
         (configuration (gethash frame teams4e--window-configurations)))
    (teams4e--cancel-frame-preview-timers frame)
    (remhash frame teams4e--window-configurations)
    (cond
     ((and (window-configuration-p configuration)
           (eq frame (window-configuration-frame configuration)))
      (set-window-configuration configuration))
     ((window-parent (selected-window))
      (quit-window t))
     (t
      (bury-buffer)))))

(defun teams4e--close-reader-to-index (index-buffer)
  "Close the selected Teams reader and return to INDEX-BUFFER.

This command deletes only the reader pane and buffer, never its Emacs frame."
  (let* ((reader-buffer (current-buffer))
         (reader-window (selected-window))
         (index-window
          (and (buffer-live-p index-buffer)
               (get-buffer-window index-buffer))))
    (cond
     ((and (window-live-p index-window)
           (not (eq reader-window index-window)))
      (when (window-parent reader-window)
        (delete-window reader-window))
      (when (buffer-live-p reader-buffer)
        (kill-buffer reader-buffer))
      (select-window index-window))
     ((buffer-live-p index-buffer)
      (switch-to-buffer index-buffer)
      (when (buffer-live-p reader-buffer)
        (kill-buffer reader-buffer)))
     (t
      (if (window-parent reader-window)
          (delete-window reader-window)
        (bury-buffer))
      (when (buffer-live-p reader-buffer)
        (kill-buffer reader-buffer))))))

(defun teams4e-chat-view-quit ()
  "Close the Teams chat reader pane and return to the chat headers."
  (interactive)
  (teams4e--close-reader-to-index
   (teams4e--recent-buffer)))

(defun teams4e-recent-refresh ()
  "Refresh the recent Teams chat inbox."
  (interactive)
  (teams4e--discard-meeting-contexts)
  (teams4e-recent))

(defun teams4e--find-chat (id)
  "Return cached chat with ID."
  (seq-find (lambda (chat) (equal id (teams4e--chat-id chat)))
            teams4e--chats))

(defun teams4e--chat-at-point ()
  "Return the Teams chat represented at point or by the current buffer."
  (cond
   ((derived-mode-p 'teams4e-chat-mode) teams4e--chat)
   ((derived-mode-p 'teams4e-recent-mode)
    (or (teams4e--find-chat (tabulated-list-get-id))
        (user-error "No chat on this row")))
   (t nil)))

(defun teams4e-recent-open ()
  "Open the chat on the current recent-chat row."
  (interactive)
  (teams4e-open-chat (teams4e--chat-at-point)))

(defun teams4e--schedule-preview ()
  "Preview the selected inbox row after the configured idle delay."
  (teams4e--cancel-preview-timer)
  (when (and teams4e-preview-on-move (tabulated-list-get-id))
    (let ((buffer (current-buffer))
          (chat-id (tabulated-list-get-id)))
      (setq teams4e--preview-timer
            (run-with-idle-timer
             teams4e-preview-delay nil
             (lambda ()
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (setq teams4e--preview-timer nil)
                   (when (equal chat-id (tabulated-list-get-id))
                     (when-let ((chat (teams4e--find-chat chat-id)))
                       (teams4e-open-chat chat t)))))))))))

(defun teams4e--recent-move (delta)
  "Move DELTA inbox rows and keep an existing reader synchronized."
  (let ((origin (point)))
    (forward-line delta)
    (beginning-of-line)
    (unless (tabulated-list-get-id)
      (goto-char origin))
    (teams4e--follow-selected-chat)))

(defun teams4e-recent-next ()
  "Move to the next chat without changing its server read state."
  (interactive)
  (teams4e--recent-move 1))

(defun teams4e-recent-previous ()
  "Move to the previous chat without changing its server read state."
  (interactive)
  (teams4e--recent-move -1))

(defun teams4e--recent-move-to (direction predicate description)
  "Move DIRECTION to the next chat matching PREDICATE.

DESCRIPTION names the match in user-facing errors."
  (let ((origin (point)) found finished)
    (while (not finished)
      (let ((before (point)))
        (forward-line direction)
        (if (= before (point))
            (setq finished t)
          (when-let* ((id (tabulated-list-get-id))
                      (chat (teams4e--find-chat id)))
            (when (funcall predicate chat)
              (setq found t finished t))))))
    (if found
        (progn
          (beginning-of-line)
          (teams4e--follow-selected-chat))
      (goto-char origin)
      (user-error "No %s chat in that direction" description))))

(defun teams4e-recent-next-unread ()
  "Move to the next unread chat, as `mu4e-headers-next-unread' does."
  (interactive)
  (teams4e--recent-move-to
   1 #'teams4e--unread-p "unread"))

(defun teams4e-recent-previous-unread ()
  "Move to the previous unread chat, as `mu4e-headers-prev-unread' does."
  (interactive)
  (teams4e--recent-move-to
   -1 #'teams4e--unread-p "unread"))

(defun teams4e--recent-goto-chat-id (chat-id)
  "Move the current Teams headers buffer to CHAT-ID and return non-nil."
  (teams4e--tabulated-goto-id chat-id))

(defun teams4e-chat-run-headers-command (&optional command)
  "Run the current key's Teams headers COMMAND from the chat reader.

The linked headers row is selected temporarily, as in mu4e view mode.  Reader
focus is retained, and a command that advances the headers replaces the one
singleton Teams reader with the newly selected chat."
  (interactive)
  (unless (derived-mode-p 'teams4e-chat-mode)
    (user-error "Open a Teams chat in the reader first"))
  (let* ((reader-buffer (current-buffer))
         (reader-window (selected-window))
         (chat-id (teams4e--chat-id teams4e--chat))
         (index-buffer (teams4e--recent-buffer))
         (index-window
          (and (buffer-live-p index-buffer)
               (get-buffer-window index-buffer)))
         (resolved
          (or command
              (lookup-key teams4e-recent-mode-map
                          (this-command-keys-vector))))
         selected-id)
    (unless (window-live-p index-window)
      (user-error "The Teams chat headers are not visible"))
    (unless (commandp resolved)
      (user-error "No Teams headers command for this key"))
    (with-selected-window index-window
      (with-current-buffer index-buffer
        ;; Filters operate on the list, even when the last filter emptied it.
        ;; Row actions must still target the chat displayed in the reader.
        (unless (or (and chat-id (teams4e--recent-goto-chat-id chat-id))
                    (memq resolved '(teams4e-bookmark-jump teams4e-bookmark-edit
                                     teams4e-filter teams4e-select-view
                                     teams-unread-filter teams4e-toggle-unread-filter)))
          (user-error "The open Teams chat is not in the current headers")))
      (let ((teams4e--inhibit-reader-follow t))
        (call-interactively resolved))
      (when (buffer-live-p index-buffer)
        (with-current-buffer index-buffer
          (when (derived-mode-p 'teams4e-recent-mode)
            (setq selected-id (tabulated-list-get-id))))))
    (when (and (buffer-live-p reader-buffer)
               (window-live-p reader-window)
               (eq (window-buffer reader-window) reader-buffer))
      (if (not selected-id)
          (teams4e--clear-chat-reader reader-buffer)
        (when (not (equal selected-id chat-id))
          (when-let ((chat (teams4e--find-chat selected-id)))
            (with-selected-window reader-window
              (teams4e-open-chat chat))))))))

(defun teams4e--preview-window ()
  "Return the visible native Teams chat transcript window, if any."
  (or (when-let ((buffer (get-buffer teams4e--read-buffer-name)))
        (get-buffer-window buffer t))
      (seq-find
       (lambda (window)
         (with-current-buffer (window-buffer window)
           (derived-mode-p 'teams4e-chat-mode)))
       (window-list nil 'nomini))))

(defun teams4e-select-preview ()
  "Select the transcript pane, matching mu4e's other-view command."
  (interactive)
  (if-let ((window (teams4e--preview-window)))
      (select-window window)
    (teams4e-recent-open)))

(defun teams4e--preview-scroll (direction)
  "Scroll the transcript pane in DIRECTION without selecting it."
  (let ((window (or (teams4e--preview-window)
                    (progn
                      (teams4e-open-chat
                       (teams4e--chat-at-point) t)
                      (teams4e--preview-window)))))
    (unless (window-live-p window)
      (user-error "No Teams transcript preview is visible"))
    (with-selected-window window
      (condition-case nil
          (if (> direction 0)
              (scroll-up-command)
            (scroll-down-command))
        ((beginning-of-buffer end-of-buffer) nil)))))

(defun teams4e-preview-scroll-down ()
  "Scroll the transcript forward, matching teams-tui-go's J action."
  (interactive)
  (teams4e--preview-scroll 1))

(defun teams4e-preview-scroll-up ()
  "Scroll the transcript backward, matching teams-tui-go's K action."
  (interactive)
  (teams4e--preview-scroll -1))

(defun teams4e--resize-index (columns)
  "Resize the Teams index window horizontally by COLUMNS."
  (unless (teams4e--preview-window)
    (user-error "Open a Teams transcript preview before resizing the index"))
  (window-resize (selected-window) columns t))

(defun teams4e-index-grow ()
  "Grow the Teams headers pane by five columns."
  (interactive)
  (teams4e--resize-index 5))

(defun teams4e-index-shrink ()
  "Shrink the Teams headers pane by five columns."
  (interactive)
  (teams4e--resize-index -5))

(defun teams4e-toggle-favorite ()
  "Toggle the current chat in the local favorites section."
  (interactive)
  (teams4e--load-state)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (chat-id (teams4e--chat-id chat))
         (enabled (not (teams4e--favorite-p chat))))
    (if enabled
        (puthash chat-id t teams4e--favorites)
      (remhash chat-id teams4e--favorites))
    (teams4e--save-state)
    (setq teams4e--chats
          (sort teams4e--chats #'teams4e--chat-updated-p))
    (teams4e--refresh-visible-recent)
    (message "%s %s"
             (if enabled "Favorited" "Removed favorite")
             (teams4e--chat-label chat))))

(defun teams4e-toggle-muted ()
  "Toggle local inbox suppression for the current Teams chat.

This does not change Teams notification settings.  Microsoft Graph does not
document a chat mute mutation, so the private state only controls the Emacs
`inbox' view; `all' continues to show the conversation."
  (interactive)
  (teams4e--load-state)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (chat-id (teams4e--chat-id chat))
         (locally-muted (gethash chat-id teams4e--muted))
         (enabled (not locally-muted)))
    (if enabled
        (puthash chat-id t teams4e--muted)
      (remhash chat-id teams4e--muted))
    (teams4e--save-state)
    (teams4e--refresh-visible-recent)
    (message "%s %s in the Teams inbox"
             (if enabled "Muted" "Unmuted")
             (teams4e--chat-label chat))))

(defun teams4e--optimistic-read-state (chat state &optional defer-redraw)
  "Apply CHAT read STATE locally and return a rollback snapshot.
DEFER-REDRAW lets a batch update every override before rendering once."
  (let* ((chat-id (teams4e--chat-id chat))
         (missing (make-symbol "missing"))
         (previous (gethash chat-id teams4e--read-overrides missing))
         (undo-state (if (teams4e--unread-p chat) 'unread 'read))
         (optimistic (cons state (teams4e--last-message-marker chat))))
    (puthash chat-id optimistic teams4e--read-overrides)
    (unless defer-redraw (teams4e--refresh-visible-recent))
    (list :chat-id chat-id
          :undo-state undo-state
          :had-previous (not (eq previous missing))
          :previous (unless (eq previous missing) previous)
          :optimistic optimistic)))

(defun teams4e--rollback-read-state (snapshot &optional defer-redraw)
  "Restore the read override in SNAPSHOT when it is still current."
  (let ((chat-id (plist-get snapshot :chat-id))
        (optimistic (plist-get snapshot :optimistic)))
    (when (eq optimistic (gethash chat-id teams4e--read-overrides))
      (if (plist-get snapshot :had-previous)
          (puthash chat-id (plist-get snapshot :previous)
                   teams4e--read-overrides)
        (remhash chat-id teams4e--read-overrides))
      (unless defer-redraw (teams4e--refresh-visible-recent)))))

(defun teams4e--update-read-sync-label ()
  "Update pending read-state status without rebuilding inbox rows."
  (when-let ((buffer (teams4e--recent-buffer)))
    (with-current-buffer buffer
      (when (stringp header-line-format)
        (setq header-line-format
              (concat
               (replace-regexp-in-string " - syncing read state\\.\\.\\." ""
                                         header-line-format t t)
               (if (> (hash-table-count teams4e--read-state-inflight) 0)
                   " - syncing read state..." "")))))))

(defun teams4e--set-read-state (state &optional quiet)
  "Set the current chat read STATE optimistically, then reconcile with Graph.

STATE is the symbol `read' or `unread'.  QUIET suppresses success messages."
  (teams4e--require-online)
  (let* ((chat (or (teams4e--chat-at-point)
                   (user-error "No Teams chat here")))
         (chat-id (teams4e--chat-id chat))
         (label (teams4e--chat-label chat))
         (args (list "teams" "chat" "mark" (symbol-name state)
                     "--chatId" chat-id)))
    (if (or (gethash chat-id teams4e--read-state-inflight)
            (bound-and-true-p teams4e--undo-inflight))
        (unless quiet (user-error "Teams read state is still syncing; wait before changing it again"))
      (let* ((snapshot (teams4e--optimistic-read-state chat state t))
             (failure
              (lambda (status detail)
                (when (eq snapshot (gethash chat-id teams4e--read-state-inflight))
                  (remhash chat-id teams4e--read-state-inflight)
                  (teams4e--rollback-read-state snapshot t)
                  (teams4e--refresh-visible-recent)
                  (teams4e--report-error args status detail)))))
        (puthash chat-id snapshot teams4e--read-state-inflight)
        (condition-case error-data
            (progn
              (teams4e--refresh-visible-recent)
              (teams4e--run-json
               args
               (lambda (_payload)
                 (when (eq snapshot (gethash chat-id teams4e--read-state-inflight))
                   (remhash chat-id teams4e--read-state-inflight)
                   (teams4e--update-read-sync-label)
                   (unless quiet (message "Marked %s %s" label state))))
               failure))
          ((error quit)
           (funcall failure "start" (error-message-string error-data))))))))

(defun teams4e-mark-read ()
  "Explicitly mark the current chat read."
  (interactive)
  (teams4e--set-read-state 'read))

(defun teams4e-mark-unread ()
  "Explicitly mark the current chat unread from its newest message."
  (interactive)
  (teams4e--set-read-state 'unread))

(defun teams4e--message-args
    (chat &optional all request-limit _ignore-date)
  "Return Graph-backend arguments to load CHAT messages.

ALL non-nil suppresses the item bound.  REQUEST-LIMIT overrides the normal
on-screen limit, primarily for automatic previews.  The date window is applied
locally so live requests always fetch the newest-created messages first."
  (let ((limit (and (not all)
                    (or request-limit teams4e-message-limit))))
    (if teams4e-offline-mode
        (list "teams" "cache" "chat" "message" "list"
              "--chatId" (teams4e--chat-id chat)
              "--limit" (if all
                            "1000000"
                          (number-to-string (or limit 1000))))
      (append
       (list "teams" "chat" "message" "list"
             "--chatId" (teams4e--chat-id chat))
       (when limit (list "--limit" (number-to-string limit)))))))

(defun teams4e--chat-window-messages (payload &optional all ignore-date)
  "Normalize PAYLOAD and apply the reader's creation-date window.
Modification-order queries can fill a bounded result with edited old messages,
omitting the newest exchange.  Filter creation dates after the newest page."
  (let ((messages (teams4e--normalize-messages (teams4e--payload-list payload))))
    (if (or all ignore-date (not teams4e-message-days))
        messages
      (let ((cutoff (time-subtract nil (days-to-time teams4e-message-days))))
        (seq-filter
         (lambda (message)
           (let ((time (teams4e--parse-message-time
                        (or (teams4e--get message 'createdDateTime) ""))))
             (or (not time) (not (time-less-p time cutoff)))))
         messages)))))

(defun teams4e--reactor-index (messages &optional chat)
  "Index names from MESSAGES and CHAT for reactions and membership events."
  (let ((names (make-hash-table :test #'equal)))
    (cl-labels ((remember (person id-key)
                  (let ((id (teams4e--get person id-key))
                        (name (teams4e--get person 'displayName)))
                    (when (stringp id)
                      (if (and (stringp name) (not (string-blank-p name)))
                          (puthash id name names)
                        (when-let ((email (teams4e--get person 'email)))
                          (unless (gethash id names) (puthash id email names))))))))
      (dolist (msg messages)
        (remember (teams4e--dig msg 'from 'user) 'id))
      (when chat
        (dolist (member (append (teams4e--get chat 'members) (teams4e--chat-members chat)))
          (remember member 'userId))))
    names))

(defun teams4e--reactor-name (reaction names)
  "Identify the actor in REACTION, using local NAMES for ID-only users."
  (let* ((actor (teams4e--get reaction 'user))
         (name (teams4e--event-identity-name actor))
         (id (teams4e--dig actor 'user 'id)))
    (cond ((and (stringp name) (not (string-blank-p name))) name)
          ((and (stringp id) (not (string-blank-p id)))
           (or (gethash id names)
               (and (equal id teams4e--connected-user-id) "You")
               id))
          (t "Unknown reactor"))))

(defun teams4e--reaction-summary (message &optional names)
  "Summarize MESSAGE reactions; include actors when given a NAMES index."
  (let ((reactions (teams4e--get message 'reactions)))
    (when (listp reactions)
      (let ((groups (make-hash-table :test #'equal)))
        (dolist (reaction reactions)
          (let ((kind (or (teams4e--get reaction 'reactionType) "reaction")))
            (push reaction (gethash kind groups))))
        (let (parts)
          (maphash (lambda (kind group)
                     (push (concat (format "%s %d" kind (length group))
                                   (when names
                                     (format " (%s)" (mapconcat
                                                      (lambda (r) (teams4e--reactor-name r names))
                                                      (reverse group) ", "))))
                           parts))
                   groups)
          (string-join (sort parts #'string<) (if names "; " ", ")))))))

(defun teams4e--graph-segment (value)
  "Encode opaque Graph path segment VALUE."
  (url-hexify-string (format "%s" value)))

(defun teams4e--absolute-inline-image-url (message source)
  "Resolve MESSAGE image SOURCE to an authenticated absolute URL."
  (let* ((source (and (stringp source) (string-trim source)))
         (message-id (teams4e--get message 'id))
         (chat-id
          (or (teams4e--get message 'chatId)
              (and teams4e--chat
                   (teams4e--chat-id teams4e--chat))))
         (team-id
          (or (teams4e--dig message 'channelIdentity 'teamId)
              (and (boundp 'teams4e-channel--team)
                   (teams4e--get teams4e-channel--team 'id))))
         (channel-id
          (or (teams4e--dig message 'channelIdentity 'channelId)
              (and (boundp 'teams4e-channel--channel)
                   (teams4e--get teams4e-channel--channel 'id))))
         (reply-to-id (teams4e--get message 'replyToId))
         (hosted-id
          (and source
               (string-match "hostedContents/\\([^/?]+\\)/\\$value" source)
               (match-string 1 source))))
    (cond
     ((not (and source (not (string-empty-p source)))) nil)
     ((or (string-prefix-p "https://" source)
          (string-prefix-p "file://" source))
      source)
     ((string-prefix-p "//graph.microsoft.com/" source)
      (concat "https:" source))
     ((or (string-prefix-p "/v1.0/" source)
          (string-prefix-p "/beta/" source))
      (concat "https://graph.microsoft.com" source))
     ((or (string-prefix-p "/chats/" source)
          (string-prefix-p "/teams/" source))
      (concat "https://graph.microsoft.com/v1.0" source))
     ((and hosted-id chat-id message-id)
      (format
       "https://graph.microsoft.com/v1.0/chats/%s/messages/%s/hostedContents/%s/$value"
       (teams4e--graph-segment chat-id)
       (teams4e--graph-segment message-id)
       hosted-id))
     ((and hosted-id team-id channel-id message-id)
      (if reply-to-id
          (format
           (concat "https://graph.microsoft.com/v1.0/teams/%s/channels/%s/"
                   "messages/%s/replies/%s/hostedContents/%s/$value")
           (teams4e--graph-segment team-id)
           (teams4e--graph-segment channel-id)
           (teams4e--graph-segment reply-to-id)
           (teams4e--graph-segment message-id)
           hosted-id)
        (format
         (concat "https://graph.microsoft.com/v1.0/teams/%s/channels/%s/"
                 "messages/%s/hostedContents/%s/$value")
         (teams4e--graph-segment team-id)
         (teams4e--graph-segment channel-id)
         (teams4e--graph-segment message-id)
         hosted-id)))
     (t nil))))

(defun teams4e--inline-images (message)
  "Return synthetic attachment objects for inline images in MESSAGE HTML."
  (let ((content (teams4e--dig message 'body 'content)) images)
    (when (and (stringp content) (string-match-p "<img[ >]" content))
      (condition-case nil
          (with-temp-buffer
            (insert "<html><body>" content "</body></html>")
            (let ((document (libxml-parse-html-region (point-min) (point-max)))
                  (index 0))
              (dolist (node (dom-by-tag document 'img))
                (when-let* ((source (dom-attr node 'src))
                            (url (teams4e--absolute-inline-image-url
                                  message source)))
                  (cl-incf index)
                  (push
                   (list
                    (cons 'id (format "inline-%s-%d"
                                      (or (teams4e--get message 'id) "image")
                                      index))
                    (cons 'contentType "hostedImage")
                    (cons 'contentUrl url)
                    (cons 'name
                          (format "%s-%d.png"
                                  (or (dom-attr node 'alt) "inline-image")
                                  index)))
                   images)))))
        (error nil)))
    (nreverse images)))

(defun teams4e--image-attachment-p (attachment)
  "Return non-nil when ATTACHMENT represents a displayable image."
  (let ((content-type (downcase
                       (or (teams4e--get attachment 'contentType) "")))
        (name (downcase (or (teams4e--get attachment 'name) ""))))
    (or (string-prefix-p "image/" content-type)
        (equal content-type "hostedimage")
        (string-match-p "\\.\\(png\\|jpe?g\\|gif\\|webp\\|bmp\\|tiff?\\)\\'"
                        name))))

(defun teams4e--message-images (message)
  "Return unique inline and attached images represented by MESSAGE."
  (let ((seen (make-hash-table :test #'equal)) images)
    (dolist (attachment
             (append (teams4e--get message 'attachments)
                     (teams4e--inline-images message)))
      (let ((url (or (teams4e--get attachment 'contentUrl)
                     (teams4e--get attachment 'webUrl))))
        (when (and (teams4e--image-attachment-p attachment)
                   (stringp url) (not (gethash url seen)))
          (puthash url t seen)
          (push attachment images))))
    (nreverse images)))

(defun teams4e--image-extension (attachment)
  "Return a conservative filename extension for ATTACHMENT."
  (let* ((name (or (teams4e--get attachment 'name) ""))
         (extension (downcase (or (file-name-extension name) "")))
         (content-type (downcase
                        (or (teams4e--get attachment 'contentType) ""))))
    (cond
     ((member extension '("png" "jpg" "jpeg" "gif" "webp" "bmp" "tif" "tiff"))
      extension)
     ((string-match "image/\\(jpeg\\|png\\|gif\\|webp\\|bmp\\|tiff\\)"
                    content-type)
      (if (equal (match-string 1 content-type) "jpeg")
          "jpg"
        (match-string 1 content-type)))
     (t "png"))))

(defun teams4e--image-cache-path (attachment)
  "Return the private cache path for ATTACHMENT."
  (let ((url (or (teams4e--get attachment 'contentUrl)
                 (teams4e--get attachment 'webUrl))))
    (expand-file-name
     (format "%s.%s" (secure-hash 'sha256 (or url "missing-image-url"))
             (teams4e--image-extension attachment))
     teams4e-image-cache-directory)))

(defun teams4e--image-cache-ready-p (path)
  "Return non-nil when PATH contains a usable cached image."
  (when (file-readable-p path)
    (when-let ((attributes (file-attributes path)))
      (> (file-attribute-size attributes) 0))))

(defun teams4e--insert-loaded-image (path name)
  "Insert cached Teams image PATH with a clickable NAME label."
  (insert "  ")
  (insert-text-button
   (format "Image: %s" name)
   'action (lambda (_button) (find-file-other-window path))
   'follow-link t
   'face 'teams4e-image-label
   'help-echo "Open image in another window")
  (insert "\n")
  (when (and (display-images-p) (file-readable-p path))
    (condition-case nil
        (let* ((window (get-buffer-window (current-buffer) t))
               (window-width (and window (window-body-width window t)))
               (max-width
                (if (and (numberp window-width) (> window-width 0))
                    (min teams4e-image-max-width
                         (max 120 (- window-width 32)))
                  teams4e-image-max-width))
               (image (create-image path nil nil
                                    :max-width max-width
                                    :max-height teams4e-image-max-height)))
          (when image
            (insert "  ")
            (insert-image image (format "[Image: %s]" name))
            (insert "\n")))
      (error nil))))

(defun teams4e--replace-image-slot
    (buffer marker token path name &optional failure)
  "Replace an image placeholder in BUFFER at MARKER matching TOKEN.

PATH and NAME describe the cached image.  With FAILURE non-nil, render a
nonfatal unavailable label instead."
  (when (and (buffer-live-p buffer) (marker-position marker))
    (with-current-buffer buffer
      (save-excursion
        (let ((inhibit-read-only t)
              (position (marker-position marker)))
          (when (equal token (get-text-property position 'teams4e-image-token))
            (let ((end (next-single-property-change
                        position 'teams4e-image-token nil (point-max)))
                  (message (get-text-property position 'teams4e-message)))
              (delete-region position end)
              (goto-char position)
              (if failure
                  (insert (propertize (format "  Image unavailable: %s\n" name)
                                      'face 'shadow))
                (teams4e--insert-loaded-image path name))
              (when message
                (teams4e--tag-message position (point) message))))))))
  (set-marker marker nil))

(defun teams4e--finish-image-process (buffer process)
  "Retire PROCESS from BUFFER and start its next queued image."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq teams4e--image-processes
            (delq process teams4e--image-processes)
            teams4e--image-active
            (max 0 (1- teams4e--image-active)))
      (teams4e--pump-image-queue))))

(defun teams4e--start-image-job (job)
  "Start one queued image download JOB in the current buffer."
  (pcase-let* ((`(,attachment ,marker ,token) job)
               (buffer (current-buffer))
               (url (or (teams4e--get attachment 'contentUrl)
                        (teams4e--get attachment 'webUrl)))
               (name (or (teams4e--get attachment 'name) "image"))
               (path (teams4e--image-cache-path attachment))
               (process nil))
    (make-directory teams4e-image-cache-directory t)
    (set-file-modes teams4e-image-cache-directory #o700)
    (setq process
          (teams4e--run-json
           (list "teams" "attachment" "download"
                 "--url" url "--destination" path)
           (lambda (payload)
             (let ((downloaded (or (teams4e--get payload 'path) path)))
               (teams4e--replace-image-slot
                buffer marker token downloaded name
                (not (teams4e--image-cache-ready-p downloaded))))
             (teams4e--finish-image-process buffer process))
           (lambda (_status _detail)
             (teams4e--replace-image-slot
              buffer marker token path name t)
             (teams4e--finish-image-process buffer process))))
    (push process teams4e--image-processes)))

(defun teams4e--pump-image-queue ()
  "Start queued transcript images up to the configured concurrency bound."
  (let ((limit (max 1 teams4e-image-download-concurrency)))
    (while (and teams4e--image-queue
                (< teams4e--image-active limit))
      (let ((job (pop teams4e--image-queue)))
        (cl-incf teams4e--image-active)
        (condition-case nil
            (teams4e--start-image-job job)
          (error
           (cl-decf teams4e--image-active)
           (pcase-let ((`(,attachment ,marker ,token) job))
             (teams4e--replace-image-slot
              (current-buffer) marker token
              (teams4e--image-cache-path attachment)
              (or (teams4e--get attachment 'name) "image") t))))))))

(defun teams4e--queue-image (attachment marker token)
  "Queue ATTACHMENT for the placeholder at MARKER matching TOKEN."
  (setq teams4e--image-queue
        (nconc teams4e--image-queue
               (list (list attachment marker token))))
  (teams4e--pump-image-queue))

(defun teams4e--insert-message-images (message &optional images)
  "Insert and asynchronously load MESSAGE IMAGES."
  (when teams4e-display-images
    (dolist (attachment (or images (teams4e--message-images message)))
      (let* ((name (or (teams4e--get attachment 'name) "image"))
             (path (teams4e--image-cache-path attachment))
             (token (format "%s:%s"
                            (or (teams4e--get message 'id) "message")
                            (secure-hash 'sha256
                                         (or (teams4e--get attachment 'contentUrl)
                                             name))))
             (start (point)))
        (cond
         ((teams4e--image-cache-ready-p path)
          (teams4e--insert-loaded-image path name))
         (teams4e-offline-mode
          (insert (propertize (format "  Image not cached: %s\n" name)
                              'face 'shadow)))
         (t
          (insert (propertize (format "  Loading image: %s\n" name)
                              'face 'shadow
                              'teams4e-image-token token))
          (teams4e--queue-image attachment
                                         (copy-marker start) token)))))))

(defun teams4e--reference-attachment-p (attachment)
  "Return non-nil when ATTACHMENT is a quoted or forwarded message reference."
  (member (downcase (or (teams4e--get attachment 'contentType) ""))
          '("messagereference" "forwardedmessagereference")))

(defun teams4e--attachment-content-object (attachment)
  "Parse ATTACHMENT's structured content, returning nil for invalid content."
  (let ((content (teams4e--get attachment 'content)))
    (cond
     ((listp content) content)
     ((stringp content)
      (condition-case nil
          (json-parse-string content :object-type 'alist :array-type 'list
                             :null-object nil :false-object nil)
        (error nil))))))

(defun teams4e--insert-card-link (label url indent)
  "Insert a card link with LABEL, URL, and string INDENT."
  (when (and (stringp url) (not (string-empty-p url)))
    (insert indent)
    (insert-text-button (or label url)
                        'shr-url url
                        'action (lambda (_button) (browse-url url))
                        'follow-link t)
    (insert "\n")))

(defun teams4e--insert-card-actions (actions indent)
  "Insert supported card ACTIONS using string INDENT."
  (dolist (action (teams4e--payload-list actions))
    (let ((type (or (teams4e--get action 'type) ""))
          (title (or (teams4e--get action 'title) "Open"))
          (url (or (teams4e--get action 'url)
                   (teams4e--get action 'target))))
      (when (or (string-match-p "OpenUrl\\'" type) (stringp url))
        (teams4e--insert-card-link title url indent)))))

(defun teams4e--insert-card-elements (elements indent)
  "Insert Adaptive Card ELEMENTS using string INDENT."
  (dolist (element (teams4e--payload-list elements))
    (let ((type (or (teams4e--get element 'type) "")))
      (pcase type
        ((or "TextBlock" "RichTextBlock")
         (when-let ((text (or (teams4e--get element 'text)
                              (teams4e--get element 'altText))))
           (insert indent (teams4e--html-to-text text) "\n")))
        ("FactSet"
         (dolist (fact (teams4e--payload-list
                        (teams4e--get element 'facts)))
           (insert indent
                   (or (teams4e--get fact 'title) "")
                   (if (teams4e--get fact 'title) ": " "")
                   (teams4e--html-to-text
                    (or (teams4e--get fact 'value) ""))
                   "\n")))
        ((or "Container" "Column")
         (teams4e--insert-card-elements
          (teams4e--get element 'items) indent))
        ("ColumnSet"
         (dolist (column (teams4e--payload-list
                          (teams4e--get element 'columns)))
           (teams4e--insert-card-elements
            (teams4e--get column 'items) indent)))
        ("Image"
         (teams4e--insert-card-link
          (or (teams4e--get element 'altText) "Card image")
          (teams4e--get element 'url) indent))
        ("ActionSet"
         (teams4e--insert-card-actions
          (teams4e--get element 'actions) indent))
        (_
         (when-let ((text (or (teams4e--get element 'text)
                              (teams4e--get element 'title))))
           (insert indent (teams4e--html-to-text text) "\n")))))))

(defun teams4e--insert-rich-attachment (attachment)
  "Render structured ATTACHMENT and return non-nil when it is a Teams card."
  (let ((content-type (or (teams4e--get attachment 'contentType) "")))
    (when (string-match-p
           "\\`application/vnd\\.microsoft\\.card\\." content-type)
      (let* ((content (teams4e--attachment-content-object attachment))
             (name (or (teams4e--get attachment 'name)
                       (and content (teams4e--get content 'title))
                       "Teams card")))
        (insert (propertize (format "  %s\n" name) 'face 'bold))
        (cond
         ((string-match-p "codesnippet\\'" content-type)
          (let ((language (and content (teams4e--get content 'language)))
                (code (and content (teams4e--get content 'code))))
            (when language (insert (propertize (format "  %s\n" language)
                                               'face 'shadow)))
            (when (stringp code)
              (dolist (line (string-lines code))
                (insert (propertize (concat "    " line "\n")
                                    'face 'fixed-pitch))))))
         (content
          (dolist (key '(subtitle subTitle text summary))
            (when-let ((text (teams4e--get content key)))
              (when (stringp text)
                (insert "  " (teams4e--html-to-text text) "\n"))))
          (teams4e--insert-card-elements
           (teams4e--get content 'body) "  ")
          (teams4e--insert-card-actions
           (teams4e--get content 'actions) "  "))
         (t (insert (propertize "  Card content is unavailable\n"
                                'face 'shadow))))
        t))))

(defun teams4e--insert-attachments (message)
  "Insert attachment links and structured cards from MESSAGE."
  (dolist (attachment (teams4e--get message 'attachments))
    (unless (or (teams4e--reference-attachment-p attachment)
                (and teams4e-display-images
                     (teams4e--image-attachment-p attachment)))
      (unless (teams4e--insert-rich-attachment attachment)
        (let ((name (or (teams4e--get attachment 'name)
                        (teams4e--get attachment 'contentType)
                        "attachment"))
              (url (or (teams4e--get attachment 'contentUrl)
                       (teams4e--get attachment 'webUrl))))
          (insert "  Attachment: ")
          (if (and (stringp url) (not (string-empty-p url)))
              (insert-text-button name
                                  'shr-url url
                                  'action (lambda (_button) (browse-url url))
                                  'follow-link t)
            (insert name))
          (insert "\n"))))))

(defun teams4e--message-reference (message)
  "Return the first parsed quoted or forwarded reference in MESSAGE."
  (seq-some
   (lambda (attachment)
     (when (teams4e--reference-attachment-p attachment)
       (let ((content (teams4e--get attachment 'content)))
         (cond
          ((listp content) content)
          ((stringp content)
           (condition-case nil
               (json-parse-string content :object-type 'alist
                                  :array-type 'list :null-object nil)
             (error nil)))))))
   (teams4e--get message 'attachments)))

(defun teams4e--message-reference-text (message &optional plain)
  "Return all quoted or forwarded content in MESSAGE, without truncation.

Return Markdown unless PLAIN is non-nil.  Both the reader and export use
this projection of the original attachment data."
  (unless (teams4e--get message 'deletedDateTime)
    (mapconcat
     (lambda (attachment)
       (let* ((reference (teams4e--attachment-content-object attachment))
              (forwarded (equal (downcase
                                 (teams4e--get attachment 'contentType))
                                "forwardedmessagereference"))
              (sender (teams4e--get reference
                                   (if forwarded 'originalMessageSender
                                     'messageSender)))
              (name (or (teams4e--dig sender 'user 'displayName)
                        (teams4e--dig sender 'application 'displayName)
                        "Unknown sender"))
              (date (and forwarded
                         (teams4e--export-time-label
                          (teams4e--get reference 'originalSentDateTime))))
              (source-id (teams4e--get reference 'originalConversationId))
              (source (and source-id
                           (seq-find
                            (lambda (chat)
                              (equal source-id (teams4e--chat-id chat)))
                            teams4e--chats)))
              (label (concat (if forwarded "Forwarded from " "") name
                             (when date (concat " | " date))
                             (when source
                               (concat " | " (teams4e--chat-label source)))))
              (preview (teams4e--get reference
                                    (if forwarded 'originalMessageContent
                                      'messagePreview)))
              (text (if (and (stringp preview)
                             (not (string-empty-p preview)))
                        (if plain
                            (teams4e--html-to-text preview)
                          (let ((teams4e--omit-markdown-images t))
                            (teams4e--html-to-markdown preview)))
                      "[Referenced content unavailable]")))
         (concat (format (if plain "> %s\n" "> **%s**\n") label)
                 (mapconcat (lambda (line) (concat "> " line))
                            (split-string text "\n") "\n"))))
     (seq-filter #'teams4e--reference-attachment-p
                 (teams4e--get message 'attachments))
     "\n\n")))

(defun teams4e--insert-message-reference (message &optional rich)
  "Insert MESSAGE's quoted and forwarded attachments.
When RICH is non-nil, use the Markdown renderer."
  (let ((text (teams4e--message-reference-text message (not rich))))
    (when (and text (not (string-empty-p text)))
      (if rich
          (teams4e--insert-rendered-markdown text)
        (teams4e--insert-indented-message-body text 'shadow)))))

(defun teams4e--insert-day-separator (created)
  "Insert a day separator for ISO timestamp CREATED."
  (let* ((label (teams4e--day-heading created))
         (content (format " %s " label))
         (rule-width 72)
         (remaining (max 4 (- rule-width (string-width content))))
         (left (/ remaining 2))
         (right (- remaining left)))
    (insert "\n"
            (propertize
             (concat (make-string left ?-) content (make-string right ?-))
             'face 'teams4e-day-separator)
            "\n\n")))

(defun teams4e--directional-message-text (text)
  "Return TEXT with display-only RTL hints for Hebrew-dominant prose.
Never reverse characters or apply bidi overrides to English runs."
  (if (or (eq teams4e-message-direction 'unicode)
          (not (string-match-p "[\u0590-\u05ff]" text)))
      text
    (let (fence)
      (mapconcat
       (lambda (line)
         (cond
          ((string-match "^[ \t>]*\\(```+\\|~~~+\\)" line)
           (let ((kind (substring (match-string 1 line) 0 1)))
             (setq fence (unless (equal fence kind) (or fence kind))))
           line)
          ((or fence (string-match-p "\\`    \\|[\u200e\u200f\u202a-\u202e\u2066-\u2069]" line)) line)
          (t
           (let ((prose (replace-regexp-in-string
                         "https?://[^ \t<>]+\\|`[^`]*`" "" line))
                 (hebrew 0) (ltr 0) first)
             (cl-loop for char across line do
                      (let ((class (get-char-code-property char 'bidi-class)))
                        (when (and (not first) (memq class '(L R AL)))
                          (setq first class))))
             (dolist (char (string-to-list prose))
               (cond
                ((and (<= #x590 char #x5ff)
                      (eq (get-char-code-property char 'bidi-class) 'R))
                 (cl-incf hebrew))
                ((eq (get-char-code-property char 'bidi-class) 'L) (cl-incf ltr))))
             (if (and (eq first 'L) (> hebrew 0)
                      (or (eq teams4e-message-direction 'hebrew) (> hebrew ltr)))
                 (let ((prefix (if (string-match
                                    "\\`[ \t>]*\\(?:[-+*] \\|[0-9]+[.)] \\|#+ \\)?" line)
                                   (match-end 0) 0)))
                   (concat (substring line 0 prefix)
                           (propertize "\u200f" 'invisible t
                                       'teams4e-direction-hint t
                                       'rear-nonsticky t)
                           (substring line prefix)))
               line)))))
       (split-string text "\n" nil) "\n"))))

(defun teams4e--strip-direction-hints (text)
  "Remove only generated display hints from copied TEXT, retaining source marks."
  (let ((pos 0) parts)
    (while (< pos (length text))
      (let ((next (next-single-property-change pos 'teams4e-direction-hint text (length text))))
        (unless (get-text-property pos 'teams4e-direction-hint text)
          (push (substring text pos next) parts))
        (setq pos next)))
    (apply #'concat (nreverse parts))))

(defun teams4e--insert-indented-message-body (body &optional face)
  "Insert multiline message BODY with a quiet two-column inset and FACE."
  (dolist (line (split-string (teams4e--directional-message-text body) "\n" nil))
    (unless (string-empty-p line) (insert "  "))
    (insert (if face (propertize line 'face face) line) "\n")))

(defun teams4e--agent-shell-markdown-available-p ()
  "Return non-nil when Agent Shell's in-place Markdown renderer is usable."
  (and (memq teams4e-message-renderer '(auto agent-shell-markdown))
       (or (featurep 'agent-shell-markdown)
           (require 'agent-shell-markdown nil t))
       (fboundp 'agent-shell-markdown-replace-markup)))

(defun teams4e--expose-rendered-links (start end)
  "Expose rendered links between START and END to standard link tools.

Keep the renderer's keymaps and styling; add only the URL property used
by SHR and link-hint.  Older Agent Shell versions store URLs in help-echo."
  (let ((pos start))
    (while (< pos end)
      (let* ((next (next-property-change pos nil end))
             (target (or (get-text-property pos 'agent-shell-markdown-url)
                         (and (get-text-property pos 'keymap)
                              (get-text-property pos 'help-echo)))))
        (when (and (stringp target)
                   (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*:" target)
                   (not (get-text-property pos 'shr-url)))
          (put-text-property pos next 'shr-url target))
        (setq pos next)))))

(defun teams4e--insert-rendered-markdown (markdown)
  "Insert MARKDOWN and render it in place with Agent Shell's renderer.

Agent Shell does not fetch images here.  Teams4e keeps responsibility for
authenticated Graph image downloads and inserts those separately."
  (let ((start (point))
        (source (teams4e--directional-message-text
                 (string-trim-right (or markdown "")))))
    (insert source "\n")
    ;; Agent Shell's alternating rows inherit the theme's search highlight.
    (let ((end (copy-marker (point) t))
          (agent-shell-markdown-table-zebra-stripe nil))
      (condition-case nil
          (atomic-change-group
            (save-restriction
              (narrow-to-region start end)
              (goto-char (point-min))
              (agent-shell-markdown-replace-markup
               :force t
               :render-images nil
               :highlight-blocks teams4e-highlight-code-blocks)))
        (error nil))
      (teams4e--expose-rendered-links start end)
      (add-text-properties start end
                           '(line-prefix "  " wrap-prefix "  "))
      (goto-char end)
      (set-marker end nil))))

(defface teams4e-mention
  '((((class color) (min-colors 89) (background light))
     :foreground "#803a78" :weight semi-bold)
    (((class color) (min-colors 89) (background dark))
     :foreground "#e0a6db" :weight semi-bold)
    (((class color)) :foreground "magenta" :weight bold)
    (t :underline t :weight bold))
  "Face for participant mentions in received messages."
  :group 'teams4e)

(defun teams4e--highlight-message-mentions (message start end)
  "Highlight MESSAGE's declared mention labels between START and END.
Do not infer mentions from arbitrary names or @ characters."
  (save-excursion
    (dolist (mention (teams4e--get message 'mentions))
      (when-let ((label (teams4e--get mention 'mentionText)))
        (when (and (stringp label) (not (string-empty-p label)))
          (goto-char start)
          (while (search-forward label end t)
            (add-face-text-property (- (point) (length label)) (point)
                                    'teams4e-mention)))))))

(defvar teams4e--message-action-keys
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "f") #'teams4e-forward-message)
    map)
  "Reader actions that also work on embedded links and attachment buttons.")

(defun teams4e--tag-message (start end message)
  "Associate the whole rendered range with MESSAGE, including embedded controls."
  (add-text-properties start end (list 'teams4e-message message
                                       'rear-nonsticky '(teams4e-message)))
  ;; A renderer's text keymap takes precedence over the reader's mode map.
  ;; Keep RET, mouse actions, and other bindings without modifying shared maps.
  (dolist (property '(keymap local-map))
    (let ((pos start))
      (while (< pos end)
        (let ((map (get-text-property pos property))
              (next (next-single-property-change pos property nil end)))
          (when (keymapp map)
            (put-text-property pos next property
                               (make-composed-keymap teams4e--message-action-keys map)))
          (setq pos next))))))

(defun teams4e--insert-message (message &optional reactor-names)
  "Insert one Teams MESSAGE into the current transcript."
  (let* ((rich (and (not (teams4e--get message 'deletedDateTime))
                    (not (teams4e--system-event-p message))
                    (teams4e--agent-shell-markdown-available-p)))
         (start (point))
         (sender (teams4e--message-sender message))
         (created (teams4e--get message 'createdDateTime))
         (body (if rich (teams4e--message-markdown-body message t)
                 (teams4e--message-body message reactor-names)))
         (images (teams4e--message-images message))
         (reactions (when (teams4e--get message 'reactions)
                      (teams4e--reaction-summary
                       message (or reactor-names (teams4e--reactor-index (list message))))))
         (own (teams4e--message-own-p message)))
    (insert (propertize (if (and own
                                 (string-blank-p
                                  (or (teams4e--dig message 'from 'user 'displayName) "")))
                            "You"
                          sender)
                        'teams4e-presence-user (teams4e--dig message 'from 'user 'id)
                        'face (if own
                                  'teams4e-own-sender
                                'teams4e-other-sender)))
    (insert (propertize (format "  %s" (teams4e--message-time-label created))
                        'face 'shadow
                        'help-echo (or created "Timestamp unavailable")))
    (when (teams4e--get message 'lastEditedDateTime)
      (insert (propertize "  edited" 'face 'shadow)))
    (insert "\n")
    (teams4e--insert-message-reference message rich)
    (let ((body-start (point)))
      (cond
       ((and rich (not (string-empty-p body)))
        (teams4e--insert-rendered-markdown body))
       ((not (string-empty-p body))
        (teams4e--insert-indented-message-body
         body (and (teams4e--system-event-p message) 'teams4e-event)))
       ((and (null images)
             (not (seq-some #'teams4e--reference-attachment-p
                            (teams4e--get message 'attachments)))
             (null (seq-remove
                    #'teams4e--reference-attachment-p
                    (teams4e--get message 'attachments))))
        (insert (propertize "  [Empty message]\n" 'face 'shadow))))
      (teams4e--highlight-message-mentions message body-start (point)))
    (teams4e--insert-message-images message images)
    (teams4e--insert-attachments message)
    (when (and reactions (not (string-empty-p reactions)))
      (insert (propertize (format "  Reactions: %s\n" reactions) 'face 'shadow)))
    (insert "\n")
    (teams4e--tag-message start (point) message)))

(defun teams4e--event-date-time (event field)
  "Return EVENT's UTC dateTime string for FIELD."
  (when-let ((value (teams4e--dig event field 'dateTime)))
    (let ((zone (teams4e--dig event field 'timeZone)))
      (if (and (stringp zone)
               (string-equal (downcase zone) "utc")
               (not (string-match-p "\\(?:[zZ]\\|[+-][0-9][0-9]:[0-9][0-9]\\)\\'"
                                    value)))
          (concat value "Z")
        value))))

(defun teams4e--format-meeting-time (value &optional date-only)
  "Format Graph date-time VALUE in the local Emacs timezone.

When DATE-ONLY is non-nil, omit the time of day."
  (when (stringp value)
    (condition-case nil
        (format-time-string (if date-only "%a, %b %e, %Y" "%a, %b %e, %Y %H:%M")
                            (date-to-time value))
      (error value))))

(defun teams4e--meeting-event (chat)
  "Return the linked calendar event attached to meeting CHAT."
  (teams4e--get (teams4e--get chat 'meetingContext) 'event))

(defun teams4e--calendar-error-detail (chat)
  "Return CHAT's linked-calendar failure detail, when present."
  (teams4e--get (teams4e--get chat 'meetingContext) 'eventError))

(defun teams4e--calendar-error-retriable-p (detail)
  "Return non-nil when linked-calendar enrichment should be retried for DETAIL."
  (and (stringp detail)
       (string-match-p
        "\\(?:no linked calendar event\\|no calendar event matched\\|timed out\\|\\(?:^\\|[^0-9]\\)\\(?:404\\|429\\)\\|not found\\|stale\\)"
        (downcase detail))))

(defun teams4e--calendar-unavailable-label (chat)
  "Return a concise, actionable calendar status label for CHAT."
  (let ((detail (teams4e--calendar-error-detail chat)))
    (cond
     ((and (stringp detail) (string-match-p "HTTP 429" detail))
      "Calendar throttled (g to retry)")
     ((and (not teams4e-mock-mode)
           (null teams4e-token-command)
           (stringp teams4e-credentials-file)
           (not (file-exists-p (expand-file-name teams4e-credentials-file))))
      "Sign in required (M-x teams4e-login)")
     ((and (stringp detail)
           (string-match-p
            "\\(?:403\\|access.*denied\\|forbidden\\|permission\\)"
            (downcase detail)))
      "Calendar permission denied")
     ((and (stringp detail)
           (string-match-p "no linked calendar event" (downcase detail)))
      "No linked calendar event")
     ((and (stringp detail)
           (string-match-p "no calendar event matched" (downcase detail)))
      "Not on your calendar")
     ((and (stringp detail)
           (string-match-p "timed out" (downcase detail)))
      "Calendar enrichment timed out")
     ((and (stringp detail)
           (string-match-p
            "\\(?:oauth\\|credential\\|graph token\\|logged out\\|bootstrap\\)"
            (downcase detail)))
      "Sign in required (M-x teams4e-login)")
     (t "Calendar unavailable (see *M365 Errors*)"))))

(defun teams4e--meeting-start-time (chat)
  "Return meeting CHAT's start as an Emacs time value."
  (when-let ((value (teams4e--event-date-time
                     (teams4e--meeting-event chat) 'start)))
    (ignore-errors (date-to-time value))))

(defun teams4e--meeting-end-time (chat)
  "Return meeting CHAT's end as an Emacs time value."
  (when-let ((value (teams4e--event-date-time
                     (teams4e--meeting-event chat) 'end)))
    (ignore-errors (date-to-time value))))

(defun teams4e--meeting-location-label (chat)
  "Return a de-duplicated human-readable location for meeting CHAT."
  (let* ((event (teams4e--meeting-event chat))
         (primary (teams4e--dig event 'location 'displayName))
         (locations
          (delq nil
                (mapcar
                 (lambda (location)
                   (teams4e--get location 'displayName))
                 (teams4e--get event 'locations))))
         (labels
          (seq-uniq
           (seq-filter
            (lambda (label)
              (and (stringp label)
                   (not (string-empty-p (string-trim label)))))
            (append (and primary (list primary)) locations))
           #'string-equal)))
    (when labels (string-join labels ", "))))

(defun teams4e--meeting-response (chat)
  "Return the signed-in user's calendar response symbol for meeting CHAT."
  (when-let ((response
              (teams4e--dig (teams4e--meeting-event chat)
                             'responseStatus 'response)))
    (intern (downcase response))))

(defun teams4e--meeting-active-event-p (chat)
  "Return non-nil when CHAT has a non-declined, non-cancelled meeting event."
  (let ((event (teams4e--meeting-event chat)))
    (and event
         (not (teams4e--get event 'isCancelled))
         (not (eq (teams4e--meeting-response chat) 'declined)))))

(defun teams4e--meeting-conflicts (chat)
  "Return loaded meeting chats whose event times overlap meeting CHAT."
  (let* ((chat-id (teams4e--chat-id chat))
         (event-id (teams4e--get (teams4e--meeting-event chat) 'id))
         (start (teams4e--meeting-start-time chat))
         (end (teams4e--meeting-end-time chat)))
    (when (and start end (teams4e--meeting-active-event-p chat))
      (seq-filter
       (lambda (other)
         (let ((other-start (teams4e--meeting-start-time other))
               (other-end (teams4e--meeting-end-time other))
               (other-event-id
                (teams4e--get (teams4e--meeting-event other) 'id)))
           (and (teams4e--meeting-chat-p other)
                (not (equal chat-id (teams4e--chat-id other)))
                (not (and event-id (equal event-id other-event-id)))
                (teams4e--meeting-active-event-p other)
                other-start other-end
                (time-less-p start other-end)
                (time-less-p other-start end))))
       teams4e--chats))))

(defun teams4e--meeting-proposal (chat)
  "Return the current account's new-time proposal for meeting CHAT."
  (or (teams4e--get (teams4e--get chat 'meetingContext) 'proposal)
      (let ((wanted (and (stringp teams4e--connected-as)
                         (downcase teams4e--connected-as))))
        (seq-some
         (lambda (attendee)
           (let ((address (teams4e--dig attendee 'emailAddress 'address)))
             (when (and wanted (stringp address)
                        (string-equal wanted (downcase address)))
               (teams4e--get attendee 'proposedNewTime))))
         (teams4e--get (teams4e--meeting-event chat) 'attendees)))))

(defun teams4e--meeting-status-label (chat)
  "Return a concise calendar status label for meeting CHAT."
  (let* ((event (teams4e--meeting-event chat))
         (start (teams4e--meeting-start-time chat))
         (end (teams4e--meeting-end-time chat))
         (now (current-time)))
    (cond
     ((teams4e--get event 'isCancelled) "Cancelled")
     ((eq (teams4e--meeting-response chat) 'declined) "Declined")
     ((teams4e--meeting-proposal chat) "New time proposed")
     ((and start end
           (not (time-less-p now start))
           (time-less-p now end))
      "In progress")
     ((eq (teams4e--meeting-response chat) 'tentativelyaccepted)
      "Tentative")
     ((and (teams4e--get event 'responseRequested)
           (memq (teams4e--meeting-response chat) '(nil none notresponded)))
      "Needs response")
     (t nil))))

(defun teams4e--meeting-upcoming-p (chat)
  "Return non-nil when meeting CHAT is upcoming or currently in progress."
  (let* ((event (teams4e--meeting-event chat))
         (start (teams4e--meeting-start-time chat))
         (end (teams4e--meeting-end-time chat))
         (boundary (or end start)))
    (and (teams4e--meeting-chat-p chat)
         (or (and event boundary
                  (not (teams4e--get event 'isCancelled))
                  (not (eq (teams4e--meeting-response chat) 'declined))
                  (time-less-p (current-time) boundary))
             (and (not event)
                  (gethash (teams4e--chat-id chat)
                           teams4e--meeting-inflight))))))

(defun teams4e--meeting-starts-before-p (left right)
  "Return non-nil when meeting chat LEFT starts before RIGHT."
  (let ((left-time (teams4e--meeting-start-time left))
        (right-time (teams4e--meeting-start-time right)))
    (cond
     ((and left-time right-time)
      (if (time-equal-p left-time right-time)
          (teams4e--chat-updated-p left right)
        (time-less-p left-time right-time)))
     (left-time t)
     (right-time nil)
     (t (teams4e--chat-updated-p left right)))))

(defun teams4e--meeting-schedule-label (chat)
  "Return the compact local schedule column for meeting CHAT."
  (when (teams4e--meeting-chat-p chat)
    (let* ((event (teams4e--meeting-event chat))
           (start (teams4e--meeting-start-time chat))
           (end (teams4e--meeting-end-time chat))
           (all-day (teams4e--get event 'isAllDay))
           (same-day
            (and start end
                 (equal (format-time-string "%Y-%m-%d" start)
                        (format-time-string "%Y-%m-%d" end)))))
      (cond
       ((and all-day start)
        (format-time-string "%a %b %e, all day" start))
       (same-day
        (format "%s-%s"
                (format-time-string "%a %b %e %H:%M" start)
                (format-time-string "%H:%M" end)))
       ((and start end)
        (format "%s - %s"
                (format-time-string "%a %b %e %H:%M" start)
                (format-time-string "%a %b %e %H:%M" end)))
       (start (format-time-string "%a %b %e %H:%M" start))
       ((gethash (teams4e--chat-id chat) teams4e--meeting-inflight)
        "Loading calendar...")
       ((teams4e--calendar-error-detail chat)
        (teams4e--calendar-unavailable-label chat))))))

(defun teams4e--meeting-row-state-label (chat)
  "Return conflict and response text for meeting CHAT's fixed state column."
  (string-join
   (delq nil
         (list
          (when (teams4e--meeting-conflicts chat)
            (propertize "Conflict" 'face 'teams4e-meeting-conflict))
          (teams4e--meeting-status-label chat)))
   "; "))

(defun teams4e--meeting-row-label (chat)
  "Return a compact one-line schedule summary for meeting CHAT."
  (string-join
   (delq nil
         (list (teams4e--meeting-schedule-label chat)
               (teams4e--meeting-row-state-label chat)
               (teams4e--meeting-location-label chat)))
   " | "))

(defun teams4e--meeting-time-label (chat)
  "Return a readable local start/end label for meeting CHAT."
  (let* ((event (teams4e--meeting-event chat))
         (start-value (teams4e--event-date-time event 'start))
         (end-value (teams4e--event-date-time event 'end))
         (start-time (and start-value
                          (ignore-errors (date-to-time start-value))))
         (end-time (and end-value (ignore-errors (date-to-time end-value))))
         (all-day (teams4e--get event 'isAllDay)))
    (cond
     ((and all-day start-value)
      (concat (teams4e--format-meeting-time start-value t) " (all day)"))
     ((and start-time end-time
           (equal (format-time-string "%Y-%m-%d" start-time)
                  (format-time-string "%Y-%m-%d" end-time)))
      (format "%s-%s"
              (teams4e--format-meeting-time start-value)
              (format-time-string "%H:%M" end-time)))
     (start-value
      (concat (teams4e--format-meeting-time start-value)
              (when end-value
                (concat " - "
                        (teams4e--format-meeting-time end-value)))))
     (t nil))))

(defun teams4e--meeting-slot-time-label (slot)
  "Return a readable local start/end label for Graph time SLOT."
  (let* ((start-value (teams4e--event-date-time slot 'start))
         (end-value (teams4e--event-date-time slot 'end))
         (start-time (and start-value
                          (ignore-errors (date-to-time start-value))))
         (end-time (and end-value (ignore-errors (date-to-time end-value)))))
    (cond
     ((and start-time end-time
           (equal (format-time-string "%Y-%m-%d" start-time)
                  (format-time-string "%Y-%m-%d" end-time)))
      (format "%s-%s"
              (teams4e--format-meeting-time start-value)
              (format-time-string "%H:%M" end-time)))
     (start-value
      (concat (teams4e--format-meeting-time start-value)
              (when end-value
                (concat " - " (teams4e--format-meeting-time end-value)))))
     (t nil))))

(defun teams4e--insert-meeting-banner ()
  "Insert time, place, status, participants, and join data for the meeting chat."
  (when (teams4e--meeting-chat-p teams4e--chat)
    (let* ((context (teams4e--get teams4e--chat 'meetingContext))
           (participants
            (teams4e--meeting-participant-names teams4e--chat))
           (when-label
            (or (teams4e--meeting-time-label teams4e--chat)
                (if (teams4e--request-live-p
                     teams4e--meeting-process)
                    "Loading calendar details..."
                  (teams4e--calendar-unavailable-label teams4e--chat))))
           (where-label
            (teams4e--meeting-location-label teams4e--chat))
           (status-label
            (teams4e--meeting-status-label teams4e--chat))
           (proposal-label
            (when-let ((proposal
                        (teams4e--meeting-proposal teams4e--chat)))
              (teams4e--meeting-slot-time-label proposal)))
           (conflicts (teams4e--meeting-conflicts teams4e--chat))
           (join-url
            (or (teams4e--dig context 'event 'onlineMeeting 'joinUrl)
                (teams4e--dig context 'onlineMeetingInfo 'joinWebUrl)
                (teams4e--dig teams4e--chat
                               'onlineMeetingInfo 'joinWebUrl))))
      (insert (propertize "Meeting details\n" 'face 'bold))
      (insert (format "When: %s\n" when-label))
      (when proposal-label
        (insert (format "Proposed: %s\n" proposal-label)))
      (when where-label (insert (format "Where: %s\n" where-label)))
      (when status-label (insert (format "Status: %s\n" status-label)))
      (when conflicts
        (insert (propertize
                 (format "Conflicts: %s\n"
                         (string-join
                          (mapcar #'teams4e--chat-label conflicts) ", "))
                 'face 'teams4e-meeting-conflict)))
      (insert (format "Participants: %s\n"
                      (if participants
                          (string-join participants ", ")
                        (if (teams4e--request-live-p
                             teams4e--meeting-process)
                            "Loading..."
                          "Unavailable"))))
      (when (stringp join-url)
        (insert-text-button "Join meeting"
                            'shr-url join-url
                            'action (lambda (_button)
                                      (teams4e--open-url-in-browser
                                       join-url))
                            'follow-link t)
        (insert "\n"))
      (insert "\n"))))

(defun teams4e--load-meeting-context (chat)
  "Load calendar and participant context for meeting CHAT in this reader."
  (when (and (teams4e--meeting-chat-p chat)
             (not teams4e-offline-mode))
    (teams4e--cancel-process teams4e--meeting-process)
    (cl-incf teams4e--meeting-request-id)
    (let ((buffer (current-buffer))
          (chat-id (teams4e--chat-id chat))
          (request-id teams4e--meeting-request-id))
      (setq
       teams4e--meeting-process
       (teams4e--fetch-meeting-context
        chat
        (lambda (context)
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (when (and (= request-id teams4e--meeting-request-id)
                         (derived-mode-p 'teams4e-chat-mode)
                         (equal chat-id
                                (teams4e--chat-id
                                 teams4e--chat)))
                (setq teams4e--meeting-process nil
                      teams4e--meeting-context context)
                ;; If messages are still loading, their callback will render
                ;; once with this context instead of rebuilding the buffer twice.
                (when teams4e--loaded-at
                  (teams4e--update-chat-transcript))))))
        (lambda (status detail)
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (when (= request-id teams4e--meeting-request-id)
                (setq teams4e--meeting-process nil))))
          (teams4e--apply-meeting-context
           chat
           `((eventError
              . ,(format
                  "Calendar metadata request failed (%s): %s"
                  status
                  (truncate-string-to-width
                   (string-trim
                    (teams4e--redacted-detail
                     (teams4e--meeting-context-args chat) (or detail "")))
                   500 nil nil t)))))
          (teams4e--report-error
           (teams4e--meeting-context-args chat) status detail)))))))

(defun teams4e--goto-reader-bottom ()
  "Move the current reader and every visible window showing it to the bottom."
  (goto-char (point-max))
  (dolist (window (get-buffer-window-list (current-buffer) nil t))
    (set-window-point window (point-max))))

(defun teams4e--goto-reader-latest ()
  "Select the newest end of the reader in its configured display order."
  (if (eq (teams4e--effective-message-order) 'newest-first)
      (progn
        (goto-char (point-min))
        (teams4e-chat-next-message)
        (dolist (window (get-buffer-window-list (current-buffer) nil t))
          (set-window-point window (point))))
    (teams4e--goto-reader-bottom))
  (teams4e--recenter-reader))

(defun teams4e--recenter-reader ()
  "Center the current reader's point in its windows without stealing focus."
  (when teams4e-reader-center-latest
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (with-selected-window window
        ;; A prefix recenters just this window, without redrawing the frame.
        (recenter '(4))))))

(defun teams4e--chat-render-key ()
  "Return the inputs that affect the current transcript presentation."
  (list teams4e--messages teams4e--chat teams4e--meeting-context
        (teams4e--effective-message-order)
        teams4e-display-images teams4e-message-renderer teams4e-message-direction))

(defun teams4e--reader-anchor (position)
  "Describe POSITION by message identity and offset, with an absolute fallback."
  (save-excursion
    (goto-char position)
    (let* ((bounds (teams4e-message-bounds))
           ;; Separators belong to the following message for anchoring only.
           (start (or (car bounds)
                      (seq-find (lambda (pos) (> pos position))
                                (teams4e--message-positions)))))
      (list (and start (teams4e--get
                        (get-text-property start 'teams4e-message) 'id))
            (and start (- position start)) position))))

(defun teams4e--reader-anchor-position (anchor)
  "Resolve ANCHOR in the rebuilt transcript without changing point."
  (save-excursion
    (let ((position (if (and (car anchor)
                             (teams4e--goto-message-id (car anchor)))
                        (min (+ (point) (nth 1 anchor))
                             (cdr (teams4e-message-bounds)))
                      (nth 2 anchor))))
      (max (point-min) (min (point-max) position)))))

(defun teams4e--reader-view-state ()
  "Capture selection and window positions before rebuilding a transcript."
  (list (teams4e--reader-anchor (point))
        (when (mark t) (teams4e--reader-anchor (mark t))) mark-active
        (mapcar
         (lambda (window)
           (list window (teams4e--reader-anchor (window-point window))
                 (teams4e--reader-anchor (window-start window))
                 (window-vscroll window t)))
         (get-buffer-window-list (current-buffer) nil t))))

(defun teams4e--restore-reader-view (state)
  "Restore selection and visible windows from STATE after a rebuild."
  (goto-char (teams4e--reader-anchor-position (car state)))
  (when (nth 1 state)
    (set-mark (teams4e--reader-anchor-position (nth 1 state))))
  (setq mark-active (nth 2 state))
  (when mark-active (setq deactivate-mark nil))
  (dolist (entry (nth 3 state))
    (let ((window (car entry)))
      (when (and (window-live-p window)
                 (eq (window-buffer window) (current-buffer)))
        (set-window-point window (teams4e--reader-anchor-position (nth 1 entry)))
        (set-window-start window (teams4e--reader-anchor-position (nth 2 entry)) t)
        (set-window-vscroll window (nth 3 entry) t)))))

(defun teams4e--reader-at-latest-p ()
  "Return non-nil only at the latest boundary, without a scrolled-away window."
  (let* ((newest-first (eq (teams4e--effective-message-order) 'newest-first))
         (boundary (if newest-first
                       (car (teams4e--message-positions))
                     (point-max))))
    (and boundary (> (buffer-size) 0) (= (point) boundary)
         (not (use-region-p))
         (seq-every-p
          (lambda (window)
            (and (= (window-point window) boundary)
                 (if newest-first
                     (<= (window-start window) boundary)
                   (>= (or (window-end window t) 0) boundary))))
          (get-buffer-window-list (current-buffer) nil t)))))

(defun teams4e--chat-header ()
  "Return the normal transcript header without rebuilding its body."
  (format "%s - %d messages - %s%s"
          (teams4e--chat-label teams4e--chat)
          (length teams4e--messages)
          (teams4e--message-order-label)
          (if teams4e--loaded-all " - complete" "")))

(defun teams4e--hidden-managed-reader-p ()
  (and teams4e--reader-managed-display (not (get-buffer-window (current-buffer) 'visible))))

(defun teams4e--show-pending-transcript (&optional window)
  "Render the latest accumulated state when the reader becomes visible."
  (when (and teams4e--render-on-return
             (or (null window) (eq (window-buffer window) (current-buffer)))
             (not (teams4e--hidden-managed-reader-p)))
    (let ((status header-line-format))
      (teams4e--render-chat)
      (setq teams4e--render-on-return nil header-line-format status))))

(defun teams4e--update-chat-transcript ()
  "Rebuild only changed transcript content, preserving selection and images."
  (if (and (equal teams4e--chat-render-state (teams4e--chat-render-key))
           (not teams4e--pending-message-id))
      (progn
        (when teams4e--jump-to-bottom-on-render
          (teams4e--goto-reader-latest))
        (setq teams4e--jump-to-bottom-on-render nil
              header-line-format (teams4e--chat-header)))
    (if (teams4e--hidden-managed-reader-p)
        (setq teams4e--render-on-return t header-line-format (teams4e--chat-header))
      (teams4e--render-chat)
      (setq teams4e--render-on-return nil))))

(defun teams4e--render-chat (&optional preserve-position)
  "Render the current chat and its cached messages.
PRESERVE-POSITION suppresses following the latest boundary when reordering."
  (let* ((inhibit-read-only t)
         (started (float-time))
         (view (teams4e--reader-view-state))
         (jump-to-bottom
          (and (not preserve-position) (not teams4e--pending-message-id)
               (or teams4e--jump-to-bottom-on-render
                   (zerop (buffer-size))
                   (teams4e--reader-at-latest-p))))
         (message-id teams4e--pending-message-id)
         (reactor-names (teams4e--reactor-index teams4e--messages teams4e--chat))
         latest-addition last-day)
    (setq teams4e--missing-added-members nil)
    (teams4e--cancel-image-loads)
    (erase-buffer)
    (insert (propertize (teams4e--chat-label teams4e--chat)
                        'face '(:height 1.25 :weight bold)))
    (insert "  ")
    (when (teams4e--get teams4e--chat 'webUrl)
      (insert-text-button "Open in Teams"
                          'shr-url (teams4e--get teams4e--chat 'webUrl)
                          'action (lambda (_button)
                                    (teams4e-open-in-browser))
                          'follow-link t))
    (insert "\n\n")
    (teams4e--insert-meeting-banner)
    (if teams4e--messages
        (dolist (message
                 (teams4e--messages-for-display
                  teams4e--messages))
          (let* ((created (or (teams4e--get message 'createdDateTime) ""))
                 (day (teams4e--local-day-key created)))
            (unless (equal day last-day)
              (setq last-day day)
              (teams4e--insert-day-separator created))
            (when (teams4e--addition-p message)
              (when (or (not latest-addition)
                        (not (eq (teams4e--effective-message-order) 'newest-first)))
                (setq latest-addition message))
              (setq teams4e--missing-added-members
                    (nconc (teams4e--missing-added-ids message reactor-names)
                           teams4e--missing-added-members)))
            (teams4e--insert-message message reactor-names)))
      (insert (propertize "No messages in the selected time window.\n" 'face 'shadow)))
    (setq teams4e--pending-message-id nil)
    (cond
     (message-id
      (goto-char (point-min))
      (teams4e--goto-message-id message-id))
     (jump-to-bottom
      (teams4e--goto-reader-latest))
     (t
      (teams4e--restore-reader-view view)))
    (setq teams4e--jump-to-bottom-on-render nil
          teams4e--chat-render-state (teams4e--chat-render-key)
          header-line-format (teams4e--chat-header))
    (teams4e--record-performance
     "Transcript render" (* 1000.0 (- (float-time) started))
     :transport "emacs" :items (length teams4e--messages))
    (when (and teams4e--missing-added-members (derived-mode-p 'teams4e-chat-mode))
      (teams4e--enrich-members (list teams4e--chat)
                               (teams4e--addition-key latest-addition)))))

(define-derived-mode teams4e-read-mode special-mode "Teams-Read"
  "Base mode for the singleton mu4e-style Teams message reader."
  (visual-line-mode 1)
  ;; Sender labels and quoted attribution must not determine body direction.
  ;; Each hard line is independent; visual wrapping stays in that paragraph.
  (setq-local bidi-display-reordering t)
  (setq-local bidi-inhibit-bpa nil)
  (setq-local bidi-paragraph-direction nil)
  (setq-local bidi-paragraph-start-re "^")
  (setq-local bidi-paragraph-separate-re "^")
  (add-function :filter-return (local 'filter-buffer-substring-function)
                #'teams4e--strip-direction-hints)
  (add-hook 'kill-buffer-hook #'teams4e--cancel-buffer-process nil t)
  (add-hook 'post-command-hook
            #'teams4e--clear-inactive-message-selection nil t)
  (setq-local truncate-lines nil))

(defvar teams4e-chat-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "g") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "M-g") #'teams4e-chat-refresh)
    (define-key map (kbd "G") #'teams4e-analyze-view)
    (define-key map (kbd "L") #'teams4e-chat-load-more)
    (define-key map (kbd "S") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "M-S") #'teams4e-toggle-message-order)
    (define-key map (kbd "c") #'teams4e-send)
    (define-key map (kbd "C") #'teams4e-send)
    (define-key map (kbd "s") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "r") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "R") #'teams4e-reply)
    (define-key map (kbd "i") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "I") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "U") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "F") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "!") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "?") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "*") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "E") #'teams4e-export-thread)
    (define-key map (kbd "Y") #'teams4e-copy-thread-markdown)
    (define-key map (kbd "y") #'teams4e-chat-back-to-inbox)
    (define-key map (kbd "M-y") #'teams4e-copy-message)
    (define-key map (kbd "M-w") #'kill-ring-save)
    (define-key map (kbd "M-h") #'teams4e-mark-message)
    (define-key map (kbd "o") #'teams4e-open-in-app)
    (define-key map (kbd "O") #'teams4e-open-in-browser)
    (define-key map (kbd "M-F") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "n") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "p") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "j") #'teams4e-thread-next)
    (define-key map (kbd "k") #'teams4e-thread-previous)
    (define-key map (kbd "N") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "P") #'teams4e-thread-previous)
    (define-key map (kbd "]") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "[") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "M-j") #'teams4e-chat-next-message)
    (define-key map (kbd "M-k") #'teams4e-chat-previous-message)
    (define-key map (kbd "M-u") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "M") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "T") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "X") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "u") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "x") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "z") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "Z") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "M-U") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "a") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "/") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "b") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "B") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "v") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "V") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "H") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "J") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "K") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "C-+") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "C-=") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "C--") #'teams4e-chat-run-headers-command)
    (define-key map (kbd "q") #'teams4e-chat-view-quit)
    (define-key map (kbd "h") #'teams4e-chat-back-to-inbox)
    map)
  "Keymap for `teams4e-chat-mode'.")

(define-derived-mode teams4e-chat-mode teams4e-read-mode
  "Teams-Read"
  "Major mode for reading a Microsoft Teams chat."
  (add-hook 'window-buffer-change-functions #'teams4e--show-pending-transcript nil t))

(defun teams4e--cancel-buffer-process ()
  "Cancel the current Teams buffer's pending Graph request."
  (when (timerp teams4e--preview-timer)
    (cancel-timer teams4e--preview-timer))
  (setq teams4e--preview-timer nil)
  (teams4e--clear-reader-deadline)
  (teams4e--cancel-process teams4e--process)
  (teams4e--cancel-process teams4e--meeting-process)
  (cl-incf teams4e--meeting-request-id)
  (setq teams4e--process nil
        teams4e--meeting-process nil)
  (teams4e--cancel-image-loads))

(defun teams4e--cancel-image-loads ()
  "Cancel image downloads owned by the current Teams transcript buffer."
  (dolist (process teams4e--image-processes)
    (teams4e--cancel-process process))
  (dolist (job teams4e--image-queue)
    (set-marker (cadr job) nil))
  (setq teams4e--image-processes nil
        teams4e--image-queue nil
        teams4e--image-active 0))

(defun teams4e--display-chat-buffer (buffer preview)
  "Display thread BUFFER beside the inbox, preserving focus for PREVIEW."
  (let* ((index-buffer (teams4e--recent-buffer))
         (index-window (and index-buffer (get-buffer-window index-buffer t))))
    (if (not (window-live-p index-window))
        (if preview (display-buffer buffer) (pop-to-buffer buffer))
      (let* ((existing (get-buffer-window buffer t))
             (available (window-total-width index-window))
             (index-size
              (max window-min-width
                   (min (- available window-min-width)
                        (floor (* (frame-width)
                                  teams4e-index-width)))))
             (right (or existing
                        (window-in-direction 'right index-window)
                        (split-window index-window index-size 'right))))
        (set-window-buffer right buffer)
        (unless preview (select-window right))))))

(defun teams4e--close-other-readers (keep-buffer)
  "Kill every Teams message reader except KEEP-BUFFER."
  (dolist (buffer (buffer-list))
    (unless (eq buffer keep-buffer)
      (with-current-buffer buffer
        (when (memq major-mode
                    '(teams4e-read-mode
                      teams4e-chat-mode
                      teams4e-channel-thread-mode))
          (kill-buffer buffer))))))

(defun teams4e--preview-cache-valid-p (chat)
  "Return non-nil when the current buffer can preview CHAT without a request."
  (and teams4e--loaded-at
       (> teams4e-preview-cache-seconds 0)
       (< (- (float-time) teams4e--loaded-at)
          teams4e-preview-cache-seconds)
       (equal teams4e--loaded-update
              (teams4e--get chat 'lastUpdatedDateTime))))

(defun teams4e--recent-chat-key (chat)
  "Identify CHAT within the configured account, backend and date window."
  (list teams4e-backend-program teams4e-credentials-file teams4e-token-command
        teams4e-bootstrap-program teams4e-cache-file
        teams4e-mock-mode teams4e-mock-state-file
        teams4e--connected-as teams4e--connected-user-id
        teams4e-message-days (teams4e--chat-id chat)))

(defun teams4e--remember-chat (&optional key)
  "Retain a bounded live snapshot, using the request's account KEY if given."
  (when (and teams4e-cache-first (> teams4e-recent-chat-cache-size 0)
             teams4e--messages)
    (let ((key (or key (teams4e--recent-chat-key teams4e--chat))))
      (setq teams4e--recent-chat-cache
            (seq-take
             (cons (cons key (last teams4e--messages
                                   (or teams4e-message-limit 300)))
                   (assoc-delete-all key teams4e--recent-chat-cache))
             teams4e-recent-chat-cache-size)))))

(defun teams4e--prepare-first-live-render ()
  "Follow cached content to the live end only if the user has not moved."
  (when teams4e--cached-reader-view
    (when (equal teams4e--cached-reader-view (teams4e--reader-view-state))
      (setq teams4e--jump-to-bottom-on-render t))
    (setq teams4e--cached-reader-view nil)))

(defun teams4e-open-chat (chat &optional preview all message-id)
  "Open native transcript buffer for CHAT.

When PREVIEW is non-nil, retain focus in the inbox window.  ALL requests
complete history, and MESSAGE-ID is selected after that history renders."
  (unless (teams4e--chat-id chat)
    (user-error "The selected chat has no identifier"))
  (let ((buffer (get-buffer-create teams4e--read-buffer-name))
        opening)
    (with-current-buffer buffer
      (unless (derived-mode-p 'teams4e-chat-mode)
        (when (derived-mode-p 'teams4e-read-mode)
          (teams4e--cancel-buffer-process))
        (teams4e-chat-mode))
      (let* ((previous-id
              (and teams4e--chat
                   (teams4e--chat-id teams4e--chat)))
             (same-chat
              (equal previous-id (teams4e--chat-id chat)))
             (reuse-preview
              (and preview same-chat (not all) (not message-id)
                   (teams4e--preview-cache-valid-p chat)))
             (same-request-running
              (and preview same-chat
                   (teams4e--request-live-p teams4e--process))))
        (setq teams4e--reader-managed-display t
              teams4e--chat chat
              teams4e--automatic-preview-p (not (null preview))
              teams4e--pending-message-id message-id
              teams4e--jump-to-bottom-on-render
              (and (not message-id)
                   (or (not preview) (not same-chat))))
        (setq opening teams4e--jump-to-bottom-on-render)
        (unless same-chat
          (teams4e--cancel-process teams4e--meeting-process)
          (cl-incf teams4e--meeting-request-id)
          (setq teams4e--meeting-process nil)
          (teams4e--cancel-image-loads)
          (setq teams4e--messages nil
                teams4e--render-on-return nil
                teams4e--loaded-at nil
                teams4e--loaded-update nil
                teams4e--loaded-all nil
                teams4e--initial-messages-shown nil
                teams4e--cached-reader-view nil
                teams4e--chat-render-state nil
                teams4e--meeting-context
                (teams4e--get chat 'meetingContext))
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert (format "Loading %s...\n" (teams4e--chat-label chat)))
            (when (and teams4e-cache-first (not all) (not message-id))
              (let ((snippet (teams4e--chat-preview chat)))
                (unless (string-empty-p snippet)
                  (insert "\nInbox preview: " snippet "\n")))))
          (when (and teams4e-cache-first (> teams4e-recent-chat-cache-size 0)
                     (not all) (not message-id))
            (when-let ((messages
                        (cdr (assoc (teams4e--recent-chat-key chat)
                                    teams4e--recent-chat-cache))))
              (setq teams4e--messages
                    (teams4e--chat-window-messages
                     (last messages (or (and preview teams4e-preview-message-limit)
                                        teams4e-message-limit 300)))
                    teams4e--initial-messages-shown t)
              (teams4e--render-chat)
              (setq teams4e--cached-reader-view (teams4e--reader-view-state)))))
        (unless (or reuse-preview same-request-running)
          (when (and same-chat (not preview) (not message-id)
                     teams4e--messages)
            (teams4e--goto-reader-latest)
            (setq teams4e--jump-to-bottom-on-render nil))
          (let ((teams4e--cache-first-open (not same-chat)))
            (teams4e-chat-refresh
             all (and preview teams4e-preview-message-limit))))
        (when (and (teams4e--meeting-chat-p chat)
                   (not (teams4e--get chat 'meetingContext))
                   (not (teams4e--request-live-p
                         teams4e--meeting-process)))
          (teams4e--load-meeting-context chat))))
    (teams4e--display-chat-buffer buffer preview)
    (with-current-buffer buffer
      (teams4e--show-pending-transcript)
      ;; Cached or synchronous results can render before the pane exists.
      (when (and opening teams4e--messages)
        (teams4e--recenter-reader))
      (when teams4e--cached-reader-view
        (setq teams4e--cached-reader-view (teams4e--reader-view-state))))
    (teams4e--close-other-readers buffer)
    (when (and teams4e-mark-read-on-open
               (not teams4e-offline-mode))
      (with-current-buffer buffer
        (teams4e--set-read-state 'read t)))))

(defun teams4e-close-inactive-transcripts ()
  "Close legacy hidden Teams transcripts while retaining the singleton reader."
  (interactive)
  (let (targets)
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (and (memq major-mode
                         '(teams4e-chat-mode
                           teams4e-channel-thread-mode))
                   (not (equal (buffer-name)
                               teams4e--read-buffer-name))
                   (not (get-buffer-window buffer t)))
          (push buffer targets))))
    (dolist (buffer targets)
      (kill-buffer buffer))
    (message "Closed %d inactive Teams transcript%s"
             (length targets) (if (= (length targets) 1) "" "s"))))

(defun teams4e-chat-back-to-inbox ()
  "Return focus to the native Teams inbox."
  (interactive)
  (if-let* ((buffer (teams4e--recent-buffer))
            (window (get-buffer-window buffer t)))
      (select-window window)
    (teams4e-inbox)))

(defun teams4e--chat-refresh-cache-first (all request-limit)
  "Start a live refresh immediately and show SQLite data while it is pending."
  (let ((teams4e--cache-first-open nil))
    (teams4e-chat-refresh all request-limit))
  (let* ((buffer (current-buffer))
         (request-id teams4e--request-id)
         (chat-id (teams4e--chat-id teams4e--chat))
         (limit (or request-limit teams4e-message-limit 300)))
    ;; A synchronous backend may already have delivered the live response.
    (unless (or teams4e--loaded-at teams4e--initial-messages-shown)
      (teams4e--run-json
       (list "teams" "cache" "chat" "message" "list"
             "--chatId" chat-id "--limit" (number-to-string limit))
       (lambda (payload)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (when (and (= request-id teams4e--request-id)
                        (derived-mode-p 'teams4e-chat-mode)
                        (equal chat-id (teams4e--chat-id teams4e--chat))
                        (not teams4e--loaded-at)
                        (not teams4e--initial-messages-shown))
               (let ((messages (teams4e--chat-window-messages payload))
                     (status header-line-format))
                 (when messages
                   (setq teams4e--messages messages
                         teams4e--loaded-all nil)
                   (if (teams4e--hidden-managed-reader-p)
                       (setq teams4e--render-on-return t)
                     (let ((teams4e-display-images nil))
                       (teams4e--render-chat)))
                   (setq teams4e--cached-reader-view (teams4e--reader-view-state))
                   (setq header-line-format
                         (if (and (stringp status)
                                  (string-match-p "failed" status))
                             "Showing cached Teams messages; live refresh failed - see *M365 Errors*"
                           "Showing cached Teams messages; refreshing..."))))))))
       ;; Cache failure must not cancel or delay the independent live request.
       #'ignore))))

(defvar-local teams4e--reader-deadline nil)

(defun teams4e--clear-reader-deadline ()
  (when (timerp teams4e--reader-deadline) (cancel-timer teams4e--reader-deadline))
  (setq teams4e--reader-deadline nil))

(defun teams4e--expire-reader-request (buffer generation)
  "End a stalled ordinary read, without affecting another reader generation."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (derived-mode-p 'teams4e-chat-mode)
                 (= generation teams4e--request-id)
                 (teams4e--request-live-p teams4e--process))
        (cl-incf teams4e--request-id)
        (teams4e--clear-reader-deadline)
        (teams4e--cancel-process teams4e--process)
        (setq teams4e--process nil
              header-line-format "Live thread request timed out; M-g to retry")
        (unless teams4e--messages
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert "No thread messages loaded. Press M-g to retry.\n")))))))

(defun teams4e-chat-refresh
    (&optional all request-limit ignore-date)
  "Refresh the current Teams chat.

With ALL non-nil, request complete history rather than the configured window.
REQUEST-LIMIT is an internal item bound.  IGNORE-DATE suppresses the normal
date window while retaining that bound, which supports incremental loading."
  (interactive "P")
  (unless (derived-mode-p 'teams4e-chat-mode)
    (user-error "Not in a Teams chat buffer"))
  (if (and teams4e--cache-first-open
           teams4e-cache-first
           (not teams4e-offline-mode)
           (not all)
           (not ignore-date))
      (teams4e--chat-refresh-cache-first all request-limit)
    (teams4e--clear-reader-deadline)
    (teams4e--cancel-process teams4e--process)
    (cl-incf teams4e--request-id)
    (let* ((buffer (current-buffer))
           (request-id teams4e--request-id)
           (chat teams4e--chat)
           (cache-key (teams4e--recent-chat-key teams4e--chat))
           (started (float-time))
           (teams4e--request-progress-callback
            (unless (or all ignore-date teams4e-offline-mode
                        teams4e--pending-message-id)
              (lambda (payload)
                (when (buffer-live-p buffer)
                  (with-current-buffer buffer
                    (when (and (= request-id teams4e--request-id)
                               (derived-mode-p 'teams4e-chat-mode)
                               (equal (teams4e--chat-id chat)
                                      (teams4e--chat-id teams4e--chat)))
                      (teams4e--prepare-first-live-render)
                      (let ((messages (teams4e--chat-window-messages payload)))
                        ;; Do not discard already visible older messages just
                        ;; because their unchanged newest page arrived first.
                        (unless (equal messages
                                       (last teams4e--messages (length messages)))
                          ;; A partial response must not evict the message
                          ;; being read.  The final response remains authoritative.
                          (setq teams4e--messages
                                (teams4e--normalize-messages
                                 (append messages teams4e--messages)))))
                      (setq teams4e--initial-messages-shown t
                            teams4e--loaded-all nil)
                      (teams4e--remember-chat cache-key)
                      (teams4e--update-chat-transcript)
                      (setq header-line-format
                            (format "%s - %d live messages; finishing refresh..."
                                    (teams4e--chat-label chat)
                                    (length (teams4e--payload-list payload))))
                      (teams4e--record-performance
                       "First live messages" (* 1000.0 (- (float-time) started))
                       :transport "persistent"
                       :items (length (teams4e--payload-list payload))))))))))
      (setq header-line-format
            (if teams4e--messages
                "Refreshing Teams messages..."
              "Loading Teams messages..."))
      (setq
       teams4e--process
       (teams4e--run-json
        (append (teams4e--message-args chat all request-limit ignore-date)
                (when (and teams4e--request-progress-callback
                           (or request-limit teams4e-message-limit)
                           (null teams4e--messages))
                  '("--pageSize" "20")))
        (lambda (payload)
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (when (and (= request-id teams4e--request-id)
                         (derived-mode-p 'teams4e-chat-mode)
                         (equal (teams4e--chat-id chat)
                                (and teams4e--chat
                                     (teams4e--chat-id
                                      teams4e--chat))))
                (teams4e--prepare-first-live-render)
                (let* ((messages
                        (teams4e--chat-window-messages payload all ignore-date))
                       (limit (and (not all)
                                   (or request-limit
                                       teams4e-message-limit))))
                  (when (and limit (> (length messages) limit))
                    (setq messages (last messages limit)))
                  (teams4e--clear-reader-deadline)
                  (setq teams4e--messages messages
                        teams4e--process nil
                        teams4e--loaded-at (float-time)
                        teams4e--loaded-update
                        (teams4e--get chat 'lastUpdatedDateTime)
                        teams4e--loaded-all
                        (or (not (null all))
                            (and ignore-date request-limit
                                 (< (length messages) request-limit))))
                  (unless (or all ignore-date teams4e-offline-mode)
                    (if messages
                        (teams4e--remember-chat cache-key)
                      (setq teams4e--recent-chat-cache
                            (assoc-delete-all cache-key
                                              teams4e--recent-chat-cache))))
                  (teams4e--update-chat-transcript))))))
        (lambda (status detail)
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (when (and (= request-id teams4e--request-id)
                         (derived-mode-p 'teams4e-chat-mode)
                         (equal (teams4e--chat-id chat)
                                (and teams4e--chat
                                     (teams4e--chat-id
                                      teams4e--chat))))
                (teams4e--clear-reader-deadline)
                (setq teams4e--process nil
                      header-line-format
                      (if teams4e--messages
                          (concat "Showing available Teams messages; live refresh "
                                  "failed - see *M365 Errors*")
                        "Teams thread load failed - see *M365 Errors*"))
                (teams4e--report-error
                 (teams4e--message-args chat all request-limit ignore-date)
                 status detail (teams4e--hidden-managed-reader-p))))))))
      (when (and (not all) (not ignore-date) (not teams4e-offline-mode)
                 (not teams4e--pending-message-id)
                 (or request-limit teams4e-message-limit)
                 (> teams4e-reader-timeout 0)
                 (teams4e--request-live-p teams4e--process))
        (setq teams4e--reader-deadline
              (run-at-time teams4e-reader-timeout nil #'teams4e--expire-reader-request
                           buffer request-id))))))

(defun teams4e-chat-load-all ()
  "Refresh the current chat with complete history."
  (interactive)
  (teams4e-chat-refresh t))

(defun teams4e-chat-load-more (&optional count)
  "Load COUNT additional older messages into the current chat.

Without a prefix argument, use `teams4e-load-more-count'.  This expands
the newest-message bound without applying the normal date window."
  (interactive "P")
  (unless (derived-mode-p 'teams4e-chat-mode)
    (user-error "Not in a Teams chat buffer"))
  (when teams4e--loaded-all
    (user-error "The complete Teams chat is already loaded"))
  (let ((step (if count
                  (prefix-numeric-value count)
                teams4e-load-more-count)))
    (unless (> step 0)
      (user-error "Message increment must be positive"))
    (teams4e-chat-refresh
     nil (+ (length teams4e--messages) step) t)))

(defun teams4e-message-at-point ()
  "Return the Teams message represented at point."
  (or (get-text-property (point) 'teams4e-message)
      (and (eobp) (> (point) (point-min))
           (get-text-property (1- (point)) 'teams4e-message))))

(defun teams4e-message-bounds (&optional position)
  "Return the rendered message bounds at POSITION, or nil.
Separators are not messages.  At end of buffer, use the last message."
  (let ((pos (or position (point))))
    (when (and (= pos (point-max)) (> pos (point-min)))
      (setq pos (1- pos)))
    (when (get-text-property pos 'teams4e-message)
      (cons (or (previous-single-property-change
                 (1+ pos) 'teams4e-message nil (point-min))
                (point-min))
            (next-single-property-change
             pos 'teams4e-message nil (point-max))))))

(defun teams4e-mark-message ()
  "Select the complete rendered message at point."
  (interactive)
  (when-let ((bounds (teams4e-message-bounds
                     (if (use-region-p) (region-beginning) (point)))))
    (when (overlayp teams4e--message-selection-overlay)
      (delete-overlay teams4e--message-selection-overlay))
    (goto-char (car bounds))
    (push-mark (cdr bounds) t t)
    (setq teams4e--message-selection-overlay
          (make-overlay (car bounds) (cdr bounds) (current-buffer) nil t))
    (overlay-put teams4e--message-selection-overlay
                 'face 'teams4e-message-selection)
    (overlay-put teams4e--message-selection-overlay 'priority 100)))

(defun teams4e--clear-inactive-message-selection ()
  "Remove the message-selection overlay after its active region is gone."
  (when (and (overlayp teams4e--message-selection-overlay)
             (not (use-region-p)))
    (delete-overlay teams4e--message-selection-overlay)
    (setq teams4e--message-selection-overlay nil)))

(defun teams4e--setup-message-expansion ()
  "Add a message-sized selection to this reader's expand-region candidates."
  (setq-local er/try-expand-list
              (cons #'teams4e-mark-message
                    (remq #'teams4e-mark-message er/try-expand-list))))

(with-eval-after-load 'expand-region
  (er/enable-mode-expansions 'teams4e-read-mode
                             #'teams4e--setup-message-expansion))

(define-key teams4e-read-mode-map (kbd "M-h") #'teams4e-mark-message)
(define-key teams4e-read-mode-map (kbd "M-w") #'kill-ring-save)

(defun teams4e--message-positions ()
  "Return starts of every rendered message region in the current buffer."
  (let ((position (point-min)) result)
    (while (< position (point-max))
      (let ((message (get-text-property position 'teams4e-message))
            (next (next-single-property-change
                   position 'teams4e-message nil (point-max))))
        (when message (push position result))
        (setq position (max (1+ position) next))))
    (nreverse result)))

(defun teams4e--message-position-index (positions)
  "Return the index in POSITIONS of the message containing point."
  (when-let* ((message (get-text-property (point) 'teams4e-message))
              (message-id (teams4e--get message 'id)))
    (cl-position
     message-id positions
     :key (lambda (position)
            (teams4e--get
             (get-text-property position 'teams4e-message) 'id))
     :test #'equal)))

(defun teams4e--message-relative-position (delta)
  "Return the rendered message position DELTA messages from point."
  (let* ((positions (teams4e--message-positions))
         (index (teams4e--message-position-index positions))
         (target-index (and index (+ index delta))))
    (if index
        (when (and (>= target-index 0) (< target-index (length positions)))
          (nth target-index positions))
      (if (> delta 0)
          (seq-find (lambda (candidate) (> candidate (point))) positions)
        (car (last (seq-take-while
                    (lambda (candidate) (< candidate (point))) positions)))))))

(defun teams4e--goto-message-id (message-id)
  "Move to rendered MESSAGE-ID and return non-nil when found."
  (let ((position
         (seq-find
          (lambda (candidate)
            (equal message-id
                   (teams4e--get
                    (get-text-property candidate 'teams4e-message) 'id)))
          (teams4e--message-positions))))
    (when position (goto-char position) t)))

(defun teams4e-chat-next-message ()
  "Move point to the next message block in the current transcript."
  (interactive)
  (let ((position (teams4e--message-relative-position 1)))
    (when position (goto-char position))))

(defun teams4e-chat-previous-message ()
  "Move point to the previous message block in the current transcript."
  (interactive)
  (let ((position (teams4e--message-relative-position -1)))
    (when position (goto-char position))))

(defconst teams4e--participant-choice
  "Find one-to-one chat by participant email..."
  "Special completion choice for resolving a direct chat.")

(defun teams4e--resolve-participant (callback)
  "Prompt for a participant email and pass the matching chat to CALLBACK."
  (let ((email (string-trim (read-string "Teams participant email: "))))
    (when (string-empty-p email) (user-error "Email is required"))
    (teams4e--run-json
     (list "teams" "chat" "get" "--participants" email)
     callback)))

(defun teams4e--choose-chat (chats callback)
  "Prompt for one of CHATS and invoke CALLBACK with it."
  (let* ((pairs (mapcar (lambda (chat)
                          (cons (teams4e--chat-choice chat) chat))
                        chats))
         (choice (completing-read
                  "Teams chat: "
                  (cons teams4e--participant-choice (mapcar #'car pairs))
                  nil t)))
    (if (equal choice teams4e--participant-choice)
        (teams4e--resolve-participant callback)
      (funcall callback (cdr (assoc choice pairs))))))

(defun teams4e--select-chat (callback)
  "Load, prompt for, and pass a Teams chat to CALLBACK."
  (let ((origin (current-buffer)))
    (teams4e--with-status
     (lambda ()
       (teams4e--load-chats
        (lambda (chats)
          (teams4e--choose-chat
           chats
           (lambda (chat)
             (if (buffer-live-p origin)
                 (with-current-buffer origin (funcall callback chat))
               (funcall callback chat))))))))))

;;;###autoload
(defun teams4e-chat (&optional participant)
  "Select and open a Teams chat.

With PARTICIPANT non-nil, resolve a one-to-one chat by participant email."
  (interactive "P")
  (if participant
      (teams4e--with-status
       (lambda ()
         (teams4e--resolve-participant #'teams4e-open-chat)))
    (teams4e--select-chat #'teams4e-open-chat)))

(defun teams4e-compose-p ()
  "Return non-nil in a Teams composer, regardless of its major mode."
  (or (bound-and-true-p teams4e-compose-edit-mode)
      (derived-mode-p 'teams4e-compose-mode)))

(defvar teams4e-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map text-mode-map)
    (define-key map (kbd "C-c C-c") #'teams4e-compose-send)
    (define-key map (kbd "C-c C-k") #'teams4e-compose-abort)
    map)
  "Keymap for `teams4e-compose-mode'.")

(define-derived-mode teams4e-compose-mode text-mode "Teams-Compose"
  "Major mode for composing a Microsoft Teams chat message."
  (visual-line-mode 1)
  (setq-local require-final-newline nil
              buffer-file-coding-system 'utf-8-unix))

(defun teams4e--direct-target (chats &optional key uncertain)
  "Build a separate-DM draft for pending CHATS with stable draft KEY.
UNCERTAIN means the first chat may already have received the message."
  (unless (and chats
               (seq-every-p (lambda (chat)
                              (and (equal "oneOnOne" (teams4e--get chat 'chatType))
                                   (stringp (teams4e--chat-id chat))
                                   (not (string-empty-p (teams4e--chat-id chat)))))
                            chats))
    (user-error "Separate messages require verified one-to-one chats"))
  (list :direct-chats chats
        :direct-key (or key (format "private-%s" (md5 (format "%s:%s" (current-time) (random)))))
        :uncertain uncertain
        :label (format "Separate DMs (%d): %s" (length chats)
                       (mapconcat #'teams4e--chat-label chats ", "))))

(defun teams4e--target-label (target)
  "Return a human-readable label for message TARGET."
  (or (and (keywordp (car-safe target)) (plist-get target :label))
      (and (teams4e--chat-id target)
           (teams4e--chat-label target))
      "Teams"))

(defun teams4e--compose-target-key (target &optional reply-to)
  "Return stable non-secret key for TARGET and optional REPLY-TO message."
  (let* ((base
          (or (teams4e--chat-id target)
              (and (keywordp (car-safe target))
                   (or (and (plist-get target :team-id)
                            (format "%s/%s"
                                    (plist-get target :team-id)
                                    (plist-get target :channel-id)))
                       (plist-get target :direct-key)
                       (plist-get target :user-emails)))
              "unknown"))
         (reply-id (teams4e--get reply-to 'id)))
    (if (and (stringp reply-id) (not (string-empty-p reply-id)))
        (format "%s/reply/%s" base reply-id)
      base)))

(defun teams4e--compose-buffer-name (target &optional reply-to)
  "Return stable compose buffer name for TARGET and optional REPLY-TO."
  (format "*Teams Compose: %s [%s]*"
          (if (plist-get target :direct-key) "Separate DMs" (teams4e--target-label target))
          (substring (md5 (teams4e--compose-target-key target reply-to))
                     0 6)))

(defun teams4e--open-compose (target &optional reply-to initial)
  "Open a multiline compose buffer for TARGET, optionally replying to REPLY-TO.

INITIAL, when non-nil, is inserted into an otherwise empty compose buffer."
  (let* ((origin (current-buffer))
         (label (teams4e--target-label target))
         (name (teams4e--compose-buffer-name target reply-to))
         (existing (get-buffer name))
         (buffer
          (get-buffer-create name))
         (fresh (not existing)))
    (if (fboundp 'teams4e-compose--display)
        (teams4e-compose--display buffer origin target)
      (pop-to-buffer buffer))
    (unless (teams4e-compose-p)
      (if (fboundp 'teams4e-compose--start-editor)
          (teams4e-compose--start-editor target reply-to)
        (teams4e-compose-mode))
      (setq fresh t))
    (setq teams4e-compose--target target
          teams4e-compose--origin origin
          teams4e-compose--reply-to reply-to)
    (when fresh
      (setq teams4e-compose--attachments nil
            teams4e-compose--mentions nil
            teams4e-compose--content-type
            teams4e-default-content-type)
      (when (fboundp 'teams4e-compose--initialize-draft)
        (teams4e-compose--initialize-draft))
      (when (and initial (= (buffer-size) 0))
        (insert initial)))
    (if (fboundp 'teams4e-compose--update-header)
        (teams4e-compose--update-header)
      (setq header-line-format
            (format "%s: %s [%s]    C-c C-c send    C-c C-k abort"
                    (if reply-to
                        (format "Reply to %s"
                                (teams4e--message-sender reply-to))
                      "To")
                    label teams4e-compose--content-type)))
    (goto-char (point-max))))

;;;###autoload
(defun teams4e-send (&optional participant)
  "Compose a Teams message for the current or selected chat.

With PARTICIPANT non-nil, prompt for email addresses.  Multiple addresses
default to one shared chat without a name.  Use d for separate DMs."
  (interactive "P")
  (cond
   (participant
    (let ((emails (split-string (read-string "Teams recipient email(s): ")
                                "[,;]" t "[ \t]+")))
      (unless emails (user-error "Email is required"))
      (if (cdr emails)
          (progn
            (teams4e--require-online)
            (teams4e--create-new-chat-for-people
             (mapcar (lambda (email) `((mail . ,email))) emails)))
        (teams4e--open-compose
         (list :user-emails (car emails) :label (car emails))))))
   ((teams4e--chat-at-point)
    (teams4e--open-compose (teams4e--chat-at-point)))
   (t
    (teams4e--select-chat #'teams4e--open-compose))))

(defun teams4e-reply ()
  "Reply to the message at point or the selected chat's latest preview."
  (interactive)
  (let* ((chat (teams4e--chat-at-point))
         (message
          (cond
           ((derived-mode-p 'teams4e-chat-mode)
            (teams4e-message-at-point))
           ((derived-mode-p 'teams4e-recent-mode)
            (teams4e--get chat 'lastMessagePreview)))))
    (unless chat (user-error "Move to a Teams chat or inbox row first"))
    (unless message
      (user-error "The selected chat has no loaded message to reply to"))
    (teams4e--open-compose chat message)))

(defun teams4e--reply-preview (message)
  "Return a compact safe preview of MESSAGE for a quoted reply attachment."
  (let* ((body (or (teams4e--utf8-safe-string
                    (teams4e--message-body message))
                   ""))
         (compact (string-trim
                   (replace-regexp-in-string "[\n\r\t ]+" " " body))))
    (if (> (length compact) 200)
        (concat (substring compact 0 199) "…")
      compact)))

(defun teams4e--send-args
    (target message &optional reply-to attachments mentions content-type)
  "Build Graph-backend arguments to send MESSAGE to TARGET.

REPLY-TO, when non-nil, is the source message for a native quoted reply."
  (let ((chat-id (teams4e--chat-id target))
        (emails (and (keywordp (car-safe target))
                     (plist-get target :user-emails)))
        (team-id (and (keywordp (car-safe target))
                      (plist-get target :team-id)))
        (channel-id (and (keywordp (car-safe target))
                         (plist-get target :channel-id)))
        (reply-id (and reply-to (teams4e--get reply-to 'id))))
    (unless (or chat-id emails (and team-id channel-id))
      (user-error "Compose target is invalid"))
    (when (and reply-to (not (and (stringp reply-id)
                                  (not (string-empty-p reply-id)))))
      (user-error "Reply target has no message ID"))
    (append
     (if (and team-id channel-id)
         '("teams" "channel" "message" "send")
       '("teams" "chat" "message" "send"))
     (cond
      ((and team-id channel-id)
       (list "--teamId" team-id "--channelId" channel-id))
      (chat-id (list "--chatId" chat-id))
      (t (list "--userEmails" emails)))
     (when reply-id
       (append
        (list "--replyToId" reply-id)
        (unless (and team-id channel-id)
          (list "--replySenderId"
                (or (teams4e--dig reply-to 'from 'user 'id) "")
                "--replySenderName"
                (or (teams4e--utf8-safe-string
                     (teams4e--message-sender reply-to))
                    "")
                "--replyPreview" (teams4e--reply-preview reply-to)))))
     (list "--message" message
           "--contentType" (or content-type "text"))
     (apply #'append
            (mapcar (lambda (path) (list "--attachment" path)) attachments))
     (apply #'append
            (mapcar (lambda (mention) (list "--mention" mention)) mentions))
     '("--output" "none"))))

(defun teams4e-compose-send ()
  "Send this draft now, or commit its explicitly chosen schedule."
  (interactive)
  (when teams4e-compose--outbox-busy (user-error "Scheduling is already in progress"))
  (if (or teams4e-compose--schedule teams4e-compose--outbox-id)
      (progn (require 'teams4e-outbox) (teams4e-outbox-submit))
    (teams4e-compose-send-now)))

(defun teams4e-compose--send-direct (build-args done)
  "Send one rendered draft to private chats in order, then call DONE.
BUILD-ARGS builds a single send for one verified chat.  Checkpoint before
each request so an interruption cannot silently retry an uncertain delivery."
  (let* ((buffer (current-buffer))
         (key (plist-get teams4e-compose--target :direct-key))
         (pending (plist-get teams4e-compose--target :direct-chats))
         (total (length pending)))
    (when (plist-get teams4e-compose--target :uncertain)
      (pcase (read-char-choice
              (format "Check DM to %s first: [s] already sent, [r] retry, [c] cancel: "
                      (teams4e--chat-label (car pending))) '(?s ?r ?c))
        (?s (pop pending))
        (?c (user-error "Draft retained"))))
    (cl-labels
        ((stop (args status detail)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (setq teams4e-compose--direct-busy nil buffer-read-only nil
                     header-line-format
                     (format "Check %s before retrying | %s"
                             (teams4e--chat-label (car pending))
                             (teams4e--target-label teams4e-compose--target)))))
           (teams4e--report-error args status detail))
         (next ()
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (if (null pending)
                   (progn
                     (setq teams4e-compose--direct-busy nil buffer-read-only nil)
                     (funcall done ""))
                 (let* ((chat (car pending))
                        (args (funcall build-args chat)))
                   (setq teams4e-compose--target (teams4e--direct-target pending key t))
                   (condition-case err
                       (progn
                         (teams4e-compose--save-draft)
                         (setq teams4e-compose--direct-busy t buffer-read-only t
                               header-line-format
                               (format "Sending private DM %d/%d to %s..."
                                       (1+ (- total (length pending))) total
                                       (teams4e--chat-label chat)))
                         (teams4e--run
                          args (lambda (_output) (pop pending) (next))
                          (lambda (status detail) (stop args status detail))))
                     (error (stop args "send" (error-message-string err))))))))))
      (next))))

(defun teams4e-compose-send-now ()
  "Send the current compose buffer through Microsoft Graph."
  (when teams4e-compose--direct-busy (user-error "Already sending private messages"))
  (when (or teams4e-compose--schedule teams4e-compose--outbox-id)
    (user-error "Scheduled draft: requeue it or cancel it in the outbox first"))
  (teams4e--require-online)
  (unless (teams4e-compose-p)
    (user-error "Not in a Teams compose buffer"))
  (let* ((buffer (current-buffer))
         (target teams4e-compose--target)
         (reply-to teams4e-compose--reply-to)
         (attachments teams4e-compose--attachments)
         (content-type teams4e-compose--content-type)
         (origin teams4e-compose--origin)
         (send-read-state (teams4e--capture-send-read-state target))
         (message-text (teams4e--utf8-safe-string
                        (string-trim (buffer-substring-no-properties
                                      (point-min) (point-max)))))
         (mentions
          (if (fboundp 'teams4e-compose--effective-mentions)
              (teams4e-compose--effective-mentions message-text)
            teams4e-compose--mentions))
         (label (teams4e--target-label target))
         inline-images)
    (when (and (string-empty-p message-text) (null attachments))
      (user-error "Message and attachment list are empty"))
    (when (fboundp 'teams4e-compose--render-body)
      (let* ((directory default-directory)
             (owned (teams4e-compose--image-directory))
             (teams4e-compose--register-image
              (lambda (file)
                (let ((path (expand-file-name file directory)))
                  (when (or (file-remote-p path) (not (file-regular-p path)))
                    (user-error "Inline image is not a local file: %s" file))
                  (unless (member path inline-images)
                    (unless (or (file-in-directory-p path owned)
                                (yes-or-no-p (format "Send local image %s to %s? " path label)))
                      (user-error "Image not sent; draft retained"))
                    (setq inline-images (append inline-images (list path))))
                  (1+ (cl-position path inline-images :test #'equal)))))
             (rendered (teams4e-compose--render-body message-text)))
        (setq content-type (car rendered)
              message-text (cdr rendered))))
    (when (or (not teams4e-confirm-send)
              (yes-or-no-p (format "Send this message to %s? " label)))
      (cl-labels
          ((build-args (destination)
             (append (teams4e--send-args
                      destination message-text reply-to attachments mentions
                      (if inline-images "html-inline" content-type))
                     (cl-loop for path in inline-images append (list "--inlineImage" path))))
           (done (_output)
             (when send-read-state
               (puthash (car send-read-state) (cdr send-read-state)
                        teams4e--pending-send-read-states))
             (when (and (buffer-live-p buffer)
                        (fboundp 'teams4e-compose--delete-draft))
               (with-current-buffer buffer
                 (teams4e-compose--delete-draft)))
             (when (buffer-live-p buffer) (kill-buffer buffer))
             (message "Teams message sent to %s" label)
             (when (buffer-live-p origin)
               (with-current-buffer origin
                 (cond
                  ((derived-mode-p 'teams4e-chat-mode)
                   (teams4e-chat-refresh))
                  ((derived-mode-p 'teams4e-recent-mode)
                   (teams4e-recent-refresh))
                  ((and (fboundp 'teams4e-channel-thread-refresh)
                        (derived-mode-p 'teams4e-channel-thread-mode))
                   (teams4e-channel-thread-refresh))
                  ((and (fboundp 'teams4e-channel-refresh)
                        (derived-mode-p 'teams4e-channel-index-mode))
                   (teams4e-channel-refresh)))))))
        (if (plist-get target :direct-chats)
            (teams4e-compose--send-direct #'build-args #'done)
          (let ((args (build-args target)))
            (setq header-line-format (format "Sending to %s..." label))
            (teams4e--run
             args #'done
             (lambda (status detail)
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (setq header-line-format
                         (format "Send to %s failed - see *M365 Errors*" label))
                   (when (fboundp 'teams4e-compose--save-draft)
                     (teams4e-compose--save-draft))))
               (teams4e--report-error args status detail)))))))))

(defun teams4e-compose-abort ()
  "Discard the current Teams compose buffer after confirmation."
  (interactive)
  (when teams4e-compose--direct-busy (user-error "Still sending private messages"))
  (when (or (= (buffer-size) 0)
            (yes-or-no-p "Discard this Teams draft? "))
    (when (fboundp 'teams4e-compose--delete-draft)
      (teams4e-compose--delete-draft))
    (kill-buffer (current-buffer))))

(defconst teams4e--web-host-regexp
  "\\(?:teams\\.microsoft\\.com\\|teams\\.cloud\\.microsoft\\)"
  "Official Teams web hosts accepted for web and desktop deep links.")

(defun teams4e--browser-url (url)
  "Return URL routed directly to Teams web instead of its app launcher."
  (if (and
       (stringp url)
       (string-match
        (concat "\\`https://\\(" teams4e--web-host-regexp
                "\\)\\(/l/[^#]*\\)\\'")
        url))
      (format "https://%s/#%s"
              (match-string 1 url) (match-string 2 url))
    url))

(defun teams4e--open-with-command (url command description)
  "Open URL with argv COMMAND and report failures using DESCRIPTION.

When COMMAND is nil, delegate to `browse-url'."
  (if (null command)
      (browse-url url)
    (unless (and (listp command)
                 (stringp (car command))
                 (not (string-empty-p (car command))))
      (user-error "%s command is not configured correctly" description))
    (condition-case error-data
        (make-process
         :name (format "teams4e-open-%s"
                       (replace-regexp-in-string "[^[:alnum:]]+" "-"
                                                 (downcase description)))
         :buffer nil
         :command (append command (list url))
         :noquery t
         :sentinel
         (lambda (process _event)
           (when (and (memq (process-status process) '(exit signal))
                      (not (zerop (process-exit-status process))))
             (message "Could not open %s with %s"
                      description (car command)))))
      (file-error
       (user-error "Could not start %s command: %s"
                   description (error-message-string error-data))))))

(defun teams4e--open-url-in-browser (url)
  "Open Teams URL in the configured web browser command."
  (teams4e--open-with-command
   (teams4e--browser-url url)
   teams4e-browser-command
   "Teams web"))

;;;###autoload
(defun teams4e-open-in-browser ()
  "Open the current chat or message in the official Teams web interface."
  (interactive)
  (let* ((message (and (derived-mode-p 'teams4e-chat-mode)
                       (teams4e-message-at-point)))
         (chat (teams4e--chat-at-point))
         (url (or (teams4e--get message 'webUrl)
                  (teams4e--get chat 'webUrl))))
    (unless (and (stringp url) (not (string-empty-p url)))
      (user-error "No Teams web URL is available here"))
    (teams4e--open-url-in-browser url)))

(defun teams4e--app-url (url)
  "Return the native Teams deep link corresponding to HTTPS URL."
  (cond
   ((and (stringp url) (string-prefix-p "msteams://" url)) url)
   ((and (stringp url)
         (string-match
          (concat "\\`https://\\(" teams4e--web-host-regexp
                  "/.*\\)\\'")
          url))
    (concat "msteams://" (match-string 1 url)))
   (t (user-error "This item does not provide a native Teams deep link"))))

(defun teams4e--open-url-in-app (url)
  "Open Teams HTTPS URL directly in the installed desktop application."
  (teams4e--open-with-command
   (teams4e--app-url url)
   teams4e-app-command
   "Teams app"))

;;;###autoload
(defun teams4e-open-in-app ()
  "Open the current chat or message directly in the Teams desktop app."
  (interactive)
  (let* ((message (and (derived-mode-p 'teams4e-chat-mode)
                       (teams4e-message-at-point)))
         (chat (teams4e--chat-at-point))
         (url (or (teams4e--get message 'webUrl)
                  (teams4e--get chat 'webUrl))))
    (unless (and (stringp url) (not (string-empty-p url)))
      (user-error "No Teams URL is available here"))
    (teams4e--open-url-in-app url)))

(defun teams4e-copy-message ()
  "Copy the readable body of the Teams message at point."
  (interactive)
  (let ((message (teams4e-message-at-point)))
    (unless message (user-error "Move point onto a Teams message first"))
    (kill-new (string-trim
               (concat (teams4e--message-reference-text message t) "\n"
                       (teams4e--message-body message))))
    (message "Copied Teams message")))

(defun teams4e--dom-children-to-markdown (node)
  "Convert NODE's children to Markdown."
  (mapconcat #'teams4e--dom-to-markdown (dom-children node) ""))

(defun teams4e--dom-plain-text (node)
  "Return NODE's literal text, preserving explicit line breaks."
  (cond
   ((stringp node) (replace-regexp-in-string "\u00a0" " " node))
   ((not (consp node)) "")
   ((eq (dom-tag node) 'br) "\n")
   (t (mapconcat #'teams4e--dom-plain-text (dom-children node) ""))))

(defun teams4e--dom-pre-to-markdown (node)
  "Convert preformatted DOM NODE to a fenced Markdown block."
  (let* ((code-node (seq-find (lambda (child)
                                (and (consp child) (eq (dom-tag child) 'code)))
                              (dom-children node)))
         (class (and code-node (dom-attr code-node 'class)))
         (language (and (stringp class)
                        (string-match "\\blanguage-\\([^ ]+\\)" class)
                        (match-string 1 class)))
         (text (string-trim-right
                (teams4e--dom-plain-text (or code-node node)))))
    (format "\n```%s\n%s\n```\n\n" (or language "") text)))

(defun teams4e--dom-list-to-markdown (node ordered)
  "Convert list DOM NODE to Markdown; ORDERED selects numeric markers."
  (let ((items (seq-filter (lambda (child)
                             (and (consp child) (eq (dom-tag child) 'li)))
                           (dom-children node))))
    (concat
     "\n"
     (mapconcat
      (lambda (pair)
        (let* ((index (car pair))
               (item (cdr pair))
               (parts (dom-children item))
               (nested (seq-filter
                        (lambda (child)
                          (and (consp child)
                               (memq (dom-tag child) '(ul ol))))
                        parts))
               (content
                (string-trim
                 (mapconcat
                  #'teams4e--dom-to-markdown
                  (seq-remove (lambda (child) (memq child nested)) parts)
                  "")))
               (marker (if ordered (format "%d. " index) "- ")))
          (concat
           marker content "\n"
           (mapconcat
            (lambda (child)
              (mapconcat (lambda (line) (concat "  " line))
                         (string-lines
                          (string-trim (teams4e--dom-to-markdown child)))
                         "\n"))
            nested "\n"))))
      (cl-loop for item in items
               for index from 1
               collect (cons index item))
      "")
     "\n")))

(defun teams4e--dom-table-cell-markdown (cell)
  "Return a compact GFM representation of table CELL."
  (let ((text (string-trim (teams4e--dom-children-to-markdown cell))))
    (setq text (replace-regexp-in-string "\n+" "<br>" text))
    (replace-regexp-in-string "|" (concat "\\" "|") text nil t)))

(defun teams4e--dom-table-to-markdown (node)
  "Convert HTML table DOM NODE into a GitHub-flavored Markdown table."
  (let* ((rows
          (mapcar
           (lambda (row)
             (mapcar #'teams4e--dom-table-cell-markdown
                     (seq-filter
                      (lambda (child)
                        (and (consp child) (memq (dom-tag child) '(th td))))
                      (dom-children row))))
           (dom-by-tag node 'tr)))
         (rows (seq-remove #'null rows))
         (width (if rows (apply #'max (mapcar #'length rows)) 0)))
    (if (zerop width)
        ""
      (let ((normalized
             (mapcar (lambda (row)
                       (append row (make-list (- width (length row)) "")))
                     rows)))
        (concat
         "\n"
         (format "| %s |\n" (string-join (car normalized) " | "))
         (format "| %s |\n" (string-join (make-list width "---") " | "))
         (mapconcat (lambda (row)
                      (format "| %s |" (string-join row " | ")))
                    (cdr normalized) "\n")
         "\n\n")))))

(defun teams4e--dom-to-markdown (node)
  "Convert a libxml DOM NODE into conservative Markdown."
  (cond
   ((stringp node) (replace-regexp-in-string "\u00a0" " " node))
   ((not (consp node)) "")
   (t
    (let* ((tag (dom-tag node))
           (children (teams4e--dom-children-to-markdown node))
           (trimmed (string-trim children)))
      (pcase tag
        ((or 'html 'body 'span) children)
        ((or 'p 'div) (concat trimmed "\n\n"))
        ('br "\n")
        ((or 'strong 'b) (if (string-empty-p trimmed) "" (format "**%s**" trimmed)))
        ((or 'em 'i) (if (string-empty-p trimmed) "" (format "*%s*" trimmed)))
        ('code
         (if (string-match-p "`" children)
             (format "``%s``" children)
           (format "`%s`" children)))
        ('pre (teams4e--dom-pre-to-markdown node))
        ('a
         (let ((url (dom-attr node 'href)))
           (cond
            ((not (stringp url)) children)
            ((string-empty-p trimmed) (format "<%s>" url))
            (t (format "[%s](%s)" trimmed url)))))
        ('img
         (if teams4e--omit-markdown-images
             ""
           (let ((url (dom-attr node 'src))
                 (alt (or (dom-attr node 'alt) "image")))
             (cond (teams4e--export-image-function
                    (funcall teams4e--export-image-function url alt teams4e--export-message nil))
                   ((stringp url) (format "![%s](%s)" alt url))
                   (t "")))))
        ('input
         (if (equal (downcase (or (dom-attr node 'type) "")) "checkbox")
             (if (dom-attr node 'checked) "[x] " "[ ] ")
           ""))
        ('li (format "- %s\n" trimmed))
        ('ul (teams4e--dom-list-to-markdown node nil))
        ('ol (teams4e--dom-list-to-markdown node t))
        ('table (teams4e--dom-table-to-markdown node))
        ('blockquote
         (concat
          (mapconcat (lambda (line) (concat "> " line))
                     (string-lines trimmed) "\n")
          "\n\n"))
        ((or 'h1 'h2 'h3 'h4 'h5 'h6)
         (if (string-empty-p trimmed)
             ""
           (let ((level (string-to-number (substring (symbol-name tag) 1))))
             (format "%s %s\n\n" (make-string level ?#) trimmed))))
        ('attachment "")
        (_ children))))))

(defun teams4e--html-to-markdown (html)
  "Convert Teams HTML fragment HTML into readable Markdown."
  (if (not (and (stringp html) (string-match-p "<[^>]+>" html)))
      (string-trim (or html ""))
    (condition-case nil
        (with-temp-buffer
          (insert "<html><body>" html "</body></html>")
          (let* ((dom (libxml-parse-html-region (point-min) (point-max)))
                 (markdown (teams4e--dom-to-markdown dom)))
            (string-trim
             (replace-regexp-in-string "\n\\{3,\\}" "\n\n" markdown))))
      (error (teams4e--html-to-text html)))))

(defun teams4e--message-markdown-body (message &optional omit-images names)
  "Return MESSAGE's body as Markdown.

NAMES resolves members in system events.
When OMIT-IMAGES is non-nil, leave image rendering to Teams4e's authenticated
image downloader."
  (let ((teams4e--omit-markdown-images omit-images)
        (content (teams4e--dig message 'body 'content)))
    (cond
     ((teams4e--get message 'deletedDateTime) "*[Deleted message]*")
     ((teams4e--system-event-p message)
      (format "*%s*" (teams4e--event-summary message names)))
     ((and (stringp content) (not (string-empty-p content)))
      (teams4e--html-to-markdown content))
     ((teams4e--get message 'subject))
     ((teams4e--get message 'summary))
     (t ""))))

(defun teams4e--message-markdown (message &optional names)
  "Return one complete Teams MESSAGE as Markdown with event member NAMES."
  (let* ((teams4e--export-message message)
         (sender (teams4e--message-sender message))
         (created (teams4e--get message 'createdDateTime))
         (body (teams4e--message-markdown-body message nil names))
         (reference (teams4e--message-reference-text message))
         (reactions (teams4e--reaction-summary message))
         attachments)
    (dolist (attachment (teams4e--get message 'attachments))
      (unless (teams4e--reference-attachment-p attachment)
        (let ((name (or (teams4e--get attachment 'name) "Attachment"))
              (url (or (teams4e--get attachment 'contentUrl)
                       (teams4e--get attachment 'webUrl))))
          (push (cond ((and teams4e--export-image-function (teams4e--image-attachment-p attachment))
                       (funcall teams4e--export-image-function url name message t))
                      ((stringp url) (format "[%s](%s)" name url))
                      (t name))
                attachments))))
    (concat
     (format "### %s - %s\n\n"
             (teams4e--message-time-label created) sender)
     (when-let ((id (teams4e--get message 'id)))
       (format "Message ID: `%s`\n\n" id))
     (when-let ((url (teams4e--get message 'webUrl)))
       (format "[Open message](%s)\n\n" url))
     (when (and reference (not (string-empty-p reference)))
       (concat reference "\n\n"))
     (if (and (string-empty-p body)
              (or (null reference) (string-empty-p reference)))
         "*[Empty message]*"
       body)
     "\n\n"
     (when attachments
       (format "**Attachments:** %s\n\n"
               (string-join (nreverse attachments) ", ")))
     (when (and reactions (not (string-empty-p reactions)))
       (format "*Reactions: %s*\n\n" reactions)))))

(defun teams4e--export-time-label (value)
  "Return ISO VALUE as a precise local export timestamp."
  (when (and (stringp value) (not (string-empty-p value)))
    (condition-case nil
        (format-time-string "%Y-%m-%d %H:%M %Z" (date-to-time value))
      (error value))))

(defun teams4e--thread-markdown (chat messages &optional history)
  "Return CHAT MESSAGES as a portable Markdown document.

HISTORY labels verified full-chat pagination or an explicitly bounded snapshot."
  (let* ((title (teams4e--chat-label chat))
         (url (teams4e--get chat 'webUrl))
         (normalized (teams4e--normalize-messages messages))
         (names (when (seq-some (lambda (msg) (teams4e--dig msg 'eventDetail 'members))
                                normalized)
                  (teams4e--reactor-index normalized chat)))
         (oldest
          (or (teams4e--get history 'oldestDateTime)
              (teams4e--get (car normalized) 'createdDateTime)))
         (newest
          (or (teams4e--get history 'newestDateTime)
              (teams4e--get (car (last normalized)) 'createdDateTime)))
         (pages (teams4e--get history 'pageCount))
         (last-day nil))
    (concat
     "# " title "\n\n"
     (format "- Exported: %s\n" (format-time-string "%Y-%m-%d %H:%M %Z"))
     (format "- Teams chat ID: `%s`\n" (teams4e--chat-id chat))
     (format "- Messages: %d\n" (length normalized))
     (cond
      ((eq t (teams4e--get history 'bounded))
       (format (concat "- History: Bounded recent snapshot, NOT full history\n"
                       "- Cutoff: %s; message cap: %s; stopped: %s\n"
                       "- Undated messages retained: %d\n")
               (or (teams4e--get history 'since) "none")
               (or (teams4e--get history 'limit) "none")
               (teams4e--get history 'stopReason)
               (or (teams4e--get history 'undatedMessageCount) 0)))
      (history
       (format "- History: Complete Microsoft Graph pagination%s\n"
               (if (numberp pages)
                   (format " (%d page%s)" pages (if (= pages 1) "" "s"))
                 ""))))
     (when (or oldest newest)
       (format "- Range: %s to %s\n"
               (or (teams4e--export-time-label oldest) "unknown")
               (or (teams4e--export-time-label newest) "unknown")))
     (when (stringp url) (format "- [Open in Microsoft Teams](%s)\n" url))
     "\n"
     (mapconcat
      (lambda (message)
        (let* ((created (or (teams4e--get message 'createdDateTime) ""))
               (day (teams4e--local-day-key created))
               (heading (unless (equal day last-day)
                          (setq last-day day)
                          (format "## %s - %s\n\n"
                                  (or day "Date unavailable")
                                  (teams4e--day-heading created)))))
          (concat heading (teams4e--message-markdown message names))))
      normalized
      ""))))

(defun teams4e--export-path (chat)
  "Return the deterministic Markdown export path for CHAT."
  (let* ((label (downcase (teams4e--chat-label chat)))
         (slug (replace-regexp-in-string "[^[:alnum:]]+" "-" label))
         (slug (truncate-string-to-width (string-trim slug "-+" "-+") 80))
         (slug (string-trim-right slug "-+")))
    (expand-file-name
     (format "%s-%s-%s.md"
             (format-time-string "%Y-%m-%d")
             (if (string-empty-p slug) "teams-thread" slug)
             (teams4e--short-id chat))
     teams4e-export-directory)))

(defun teams4e--write-thread-export (path chat messages &optional history)
  "Write CHAT MESSAGES and HISTORY to Markdown PATH with private permissions."
  (teams4e--save-export-markdown path (teams4e--thread-markdown chat messages history)))

(defun teams4e--save-export-markdown (path markdown)
  "Atomically publish complete MARKDOWN at PATH with private permissions."
  (make-directory (file-name-directory path) t)
  (let ((temp (make-temp-file (expand-file-name ".teams4e-" (file-name-directory path)))))
    (unwind-protect
        (progn (with-temp-file temp (insert markdown)) (rename-file temp path t))
      (when (file-exists-p temp) (delete-file temp))))
  path)

(defun teams4e--export-image-url (source chat msg attachment)
  "Resolve a Teams image using the exported CHAT, never the active reader."
  (let* ((channel (teams4e--get chat 'channelIdentity))
         (root (teams4e--get chat 'rootId))
         (teams4e--chat nil)
         (teams4e-channel--team nil)
         (teams4e-channel--channel nil)
         (context (if channel
                      (append `((chatId . nil) (channelIdentity . ,channel)
                                (replyToId . ,(unless (equal root (teams4e--get msg 'id)) root)))
                              msg)
                    (cons (cons 'chatId (teams4e--chat-id chat)) msg)))
         (url (teams4e--absolute-inline-image-url context source)))
    (when (and url
               (or (and (string-prefix-p "https://graph.microsoft.com/" url)
                        (string-match-p "/hostedContents/[^/?#]+/\\$value\\(?:[?].*\\)?\\'" url))
                   (and attachment (string-prefix-p "https://" url))
                   (and teams4e-mock-mode (string-prefix-p "file:///" url)
                        (file-in-directory-p
                         (url-unhex-string (substring url 7))
                         (concat (file-name-sans-extension teams4e-mock-state-file) ".attachments")))))
      url)))

(defun teams4e--export-image-suffix (path)
  "Recognize raster image bytes even when Emacs has no image decoder."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path nil 0 16)
    (let ((bytes (buffer-string)))
      (cond ((string-prefix-p "\211PNG\r\n\032\n" bytes) "png")
            ((string-prefix-p "\377\330\377" bytes) "jpg")
            ((or (string-prefix-p "GIF87a" bytes) (string-prefix-p "GIF89a" bytes)) "gif")
            ((and (string-prefix-p "RIFF" bytes) (>= (length bytes) 12)
                  (equal "WEBP" (substring bytes 8 12))) "webp")
            ((string-prefix-p "BM" bytes) "bmp")
            ((or (string-prefix-p "II*\0" bytes) (string-prefix-p "MM\0*" bytes)) "tif")))))

(defun teams4e--export-with-images (path chat messages history done)
  "Save a Markdown bundle at PATH.  Call DONE after all images settle."
  (let ((files (make-hash-table :test #'equal))
        directory
        (account (teams4e--recent-chat-key chat))
        queue)
    (cl-labels
        ((render (source alt msg attachment)
           (let* ((url (teams4e--export-image-url source chat msg attachment))
                  (label (replace-regexp-in-string "[][\\\n\r]" " " (or alt "image")))
                  (file (and url (gethash url files))))
             (when (and url (not file) (not teams4e-offline-mode))
               (puthash url 'pending files)
               (push url queue))
             (if (stringp file)
                 (format "![%s](%s/%s)" label
                         (url-hexify-string (file-name-nondirectory directory)) file)
               (format "[Image unavailable: %s]" label))))
         (finish ()
           (let ((teams4e--export-image-function #'render))
             (teams4e--write-thread-export path chat messages history))
           (funcall done path))
         (next ()
           (if (or (null queue) teams4e-offline-mode
                   (not (equal account (teams4e--recent-chat-key chat))))
               (finish)
             (let* ((url (pop queue))
                    (tmp (make-temp-file (expand-file-name ".download-" directory)))
                    (settle
                     (lambda (ok)
                       (unwind-protect
                           (when-let* ((suffix (and ok (teams4e--export-image-suffix tmp)))
                                       (name (concat (secure-hash 'sha256 url) "." suffix)))
                             (set-file-modes tmp #o600)
                             (rename-file tmp (expand-file-name name directory) t)
                             (puthash url name files))
                         (when (file-exists-p tmp) (delete-file tmp))
                         (run-at-time 0 nil #'next)))))
               (condition-case nil
                   (teams4e--run-json
                    (list "teams" "attachment" "download" "--url" url "--destination" tmp)
                    (lambda (_) (funcall settle t))
                    (lambda (&rest _) (funcall settle nil)))
                 (error (funcall settle nil)))))))
      ;; Discover only images the Markdown renderer actually emits.
      (let ((markdown (let ((teams4e--export-image-function #'render))
                        (teams4e--thread-markdown chat messages history))))
        (make-directory (file-name-directory path) t)
        (if (null queue)
            (progn
              (teams4e--save-export-markdown path markdown)
              (funcall done path))
          ;; Keep concurrent/repeated exports from mixing attachments.
          (setq directory (make-temp-file (concat (file-name-sans-extension path) ".assets-") t))
          (message "Exporting %d Teams thread image(s)..." (length queue))
          (next))))))

(defun teams4e--finish-thread-export
    (chat messages open &optional after-export history)
  "Write complete CHAT MESSAGES and finish the export operation.

When OPEN is non-nil, visit the file.  When AFTER-EXPORT is non-nil, call it
with the absolute saved path after the mode-0600 file has been written."
  (teams4e--export-with-images
   (teams4e--export-path chat) chat messages history
   (lambda (saved-path)
     (cond (after-export (funcall after-export saved-path))
           (open (find-file-other-window saved-path))
           (t (message "Exported Teams thread to %s" (abbreviate-file-name saved-path))))
     saved-path)))

(defun teams4e--copy-thread-markdown (chat messages &optional history)
  "Copy complete CHAT MESSAGES and HISTORY to the kill ring as Markdown."
  (let ((markdown (teams4e--thread-markdown chat messages history)))
    (kill-new markdown)
    (message "Copied complete Teams thread as Markdown (%d messages)"
             (length messages))
    markdown))

(defun teams4e--full-history-args (chat)
  "Return a live, explicitly exhaustive history request for CHAT."
  (when teams4e-offline-mode
    (user-error
     "Complete thread export requires online mode; cached history may be partial"))
  (list "teams" "chat" "message" "export"
        "--chatId" (teams4e--chat-id chat)))

(defun teams4e--full-history-result (payload)
  "Validate PAYLOAD and return its messages and completion metadata."
  (unless (eq t (teams4e--get (teams4e--get payload 'history) 'complete))
    (error "Teams backend did not confirm complete history pagination"))
  (teams4e--history-result payload))

(defun teams4e--history-result (payload)
  "Check raw row count in PAYLOAD before normalizing messages.
Callers must separately validate complete-history or bounded-snapshot coverage."
  (let* ((history (teams4e--get payload 'history))
         (messages (teams4e--payload-list (teams4e--get payload 'value)))
         (reported-count (teams4e--get history 'messageCount)))
    (when (and (numberp reported-count)
               (/= reported-count (length messages)))
      (error "Teams history count mismatch: backend %d, received %d"
             reported-count (length messages)))
    ;; The backend counts received rows, including repeated IDs across pages.
    (list :messages (teams4e--normalize-messages messages) :history history)))

(defun teams4e--copy-chat-thread-markdown (chat)
  "Fetch and copy complete CHAT history as Markdown."
  (message "Copying complete Teams history for %s..."
           (teams4e--chat-label chat))
  (teams4e--run-json
   (teams4e--full-history-args chat)
   (lambda (payload)
     (let ((result (teams4e--full-history-result payload)))
       (teams4e--copy-thread-markdown
        chat (plist-get result :messages) (plist-get result :history))))))

(defun teams4e--export-thread (chat open &optional after-export)
  "Export complete CHAT history, visiting the output when OPEN is non-nil.

Call AFTER-EXPORT with the saved path when it is non-nil."
  (message "Exporting complete Teams history for %s..."
           (teams4e--chat-label chat))
  (teams4e--run-json
   (teams4e--full-history-args chat)
   (lambda (payload)
     (let ((result (teams4e--full-history-result payload)))
       (teams4e--finish-thread-export
        chat (plist-get result :messages) open after-export
        (plist-get result :history))))))

(defun teams4e-export-thread (&optional open)
  "Download a complete Teams thread as Markdown.

Use the chat at point or current thread; otherwise prompt for a chat.  With
prefix argument OPEN, visit the exported file after writing it."
  (interactive "P")
  (if-let ((chat (teams4e--chat-at-point)))
      (teams4e--export-thread chat open)
    (teams4e--select-chat
     (lambda (selected) (teams4e--export-thread selected open)))))

(defun teams4e-copy-thread-markdown ()
  "Fetch and copy a complete Teams chat as Markdown.

Use the chat at point or current thread; otherwise prompt for a chat."
  (interactive)
  (if-let ((chat (teams4e--chat-at-point)))
      (teams4e--copy-chat-thread-markdown chat)
    (teams4e--select-chat
     #'teams4e--copy-chat-thread-markdown)))

(defun teams4e--capture-file ()
  "Resolve the local Org capture file for Teams messages and threads."
  (expand-file-name
   (or teams4e-capture-file
       (expand-file-name
        "teams.org"
        (or (and (boundp 'org-directory) org-directory)
            (expand-file-name "Documents" "~"))))))

(defun teams4e--capture-property (property)
  "Return inherited Org PROPERTY at point as a nonempty string."
  (let ((value (org-entry-get nil property t)))
    (and (stringp value) (not (string-empty-p value)) value)))

(defun teams4e--capture-context-match-p (context)
  "Return non-nil when the Org entry at point represents CONTEXT."
  (let ((chat-id (teams4e--get context 'chatId))
        (team-id (teams4e--get context 'teamId))
        (channel-id (teams4e--get context 'channelId))
        (thread-id (teams4e--get context 'threadId)))
    (if (stringp chat-id)
        (equal chat-id (teams4e--capture-property "TEAMS_CHAT"))
      (and (stringp team-id) (stringp channel-id) (stringp thread-id)
           (equal team-id
                  (teams4e--capture-property "TEAMS_TEAM_ID"))
           (equal channel-id
                  (teams4e--capture-property "TEAMS_CHANNEL_ID"))
           (equal thread-id
                  (teams4e--capture-property "TEAMS_THREAD"))))))

(defun teams4e--find-org-capture (context)
  "Return the best existing Org marker for Teams capture CONTEXT.

An exact message property wins; otherwise the conversation heading is used.
The Org file itself is authoritative, so no secondary linkage index is kept."
  (let ((file (teams4e--capture-file))
        (message-id (teams4e--get context 'selectedMessageId))
        message-marker conversation-marker)
    (when (file-readable-p file)
      (require 'org)
      (let ((buffer (find-file-noselect file)))
        (with-current-buffer buffer
          (save-restriction
           (widen)
           (org-map-entries
            (lambda ()
              (when (teams4e--capture-context-match-p context)
                (unless conversation-marker
                  (setq conversation-marker (copy-marker (point))))
                (when (and (stringp message-id)
                           (equal message-id
                                  (teams4e--capture-property
                                   "TEAMS_MESSAGE")))
                  (setq message-marker (copy-marker (point))))))
            nil 'file)))))
    (or message-marker conversation-marker)))

(defun teams4e--jump-to-capture-context (context)
  "Visit the existing Org capture for CONTEXT and return non-nil when found."
  (when-let ((marker (teams4e--find-org-capture context)))
    (pop-to-buffer (marker-buffer marker))
    (goto-char marker)
    (org-show-context)
    (org-reveal)
    t))

(defun teams4e--captured-chat-table ()
  "Return chat IDs derived from the Org capture file.

Reuse one in-memory snapshot while the source path, size, and modification time
are unchanged.  No index is written to disk."
  (when (>= (- (float-time) teams4e--captured-chat-checked-at)
            teams4e--captured-chat-check-seconds)
    (setq teams4e--captured-chat-checked-at (float-time))
    (let* ((file (teams4e--capture-file))
           (attributes (file-attributes file 'string))
           (signature
            (list file
                  (and attributes (file-attribute-size attributes))
                  (and attributes
                       (file-attribute-modification-time attributes)))))
      (unless (equal signature teams4e--captured-chat-signature)
        (let ((table (make-hash-table :test #'equal)))
          (when (and attributes (file-readable-p file))
            (require 'org)
            (with-temp-buffer
              (insert-file-contents file)
              (delay-mode-hooks (org-mode))
              (org-map-entries
               (lambda ()
                 (when-let ((chat-id
                             (teams4e--capture-property "TEAMS_CHAT")))
                   (puthash chat-id t table)))
               nil nil)))
          (setq teams4e--captured-chat-signature signature
                teams4e--captured-chat-table table)))))
  teams4e--captured-chat-table)

(defun teams4e--captured-p (chat)
  "Return non-nil when CHAT appears in the current transient capture table."
  (and (hash-table-p teams4e--captured-chat-table)
       (gethash (teams4e--chat-id chat)
                teams4e--captured-chat-table)))

(defun teams4e--capture-one-line (value)
  "Return VALUE as a single trimmed line suitable for Org metadata."
  (when value
    (string-trim
     (replace-regexp-in-string "[\n\r\t ]+" " " (format "%s" value)))))

(defun teams4e--capture-context-property (context key)
  "Return CONTEXT value for KEY as a nonempty single line."
  (let ((value (teams4e--capture-one-line
                (teams4e--get context key))))
    (and value (not (string-empty-p value)) value)))

(defun teams4e--chat-capture-context (chat &optional message)
  "Build complete Org capture metadata for CHAT and selected MESSAGE."
  (let* ((chat-url (teams4e--get chat 'webUrl))
         (message-url (teams4e--get message 'webUrl))
         (meeting-context (teams4e--get chat 'meetingContext))
         (meeting-event (teams4e--get meeting-context 'event))
         (channel-p (equal (teams4e--get chat 'chatType) "channel")))
    `((kind . ,(if channel-p "channel" "chat"))
      (title . ,(teams4e--chat-label chat))
      (conversationType . ,(teams4e--chat-type-label chat))
      (chatId . ,(unless channel-p (teams4e--chat-id chat)))
      (teamId . ,(teams4e--get chat 'teamId))
      (teamName . ,(teams4e--get chat 'teamName))
      (channelId . ,(teams4e--get chat 'channelId))
      (channelName . ,(teams4e--get chat 'channelName))
      (threadId . ,(teams4e--get chat 'threadId))
      (conversationUrl . ,chat-url)
      (selectedMessageId . ,(teams4e--get message 'id))
      (selectedMessageUrl . ,message-url)
      (sourceUrl . ,(or message-url chat-url))
      (updated . ,(or (teams4e--get message 'createdDateTime)
                      (teams4e--get chat 'lastUpdatedDateTime)))
      (meetingStart . ,(teams4e--event-date-time meeting-event 'start))
      (meetingEnd . ,(teams4e--event-date-time meeting-event 'end))
      (participants
       . ,(when-let ((names (and (teams4e--meeting-chat-p chat)
                                 (teams4e--meeting-participant-names chat))))
            (string-join names ", "))))))

(defconst teams4e--capture-property-map
  '(("TEAMS_KIND" . kind)
    ("TEAMS_TITLE" . title)
    ("TEAMS_CHAT" . chatId)
    ("TEAMS_TYPE" . conversationType)
    ("TEAMS_TEAM_ID" . teamId)
    ("TEAMS_TEAM" . teamName)
    ("TEAMS_CHANNEL_ID" . channelId)
    ("TEAMS_CHANNEL" . channelName)
    ("TEAMS_THREAD" . threadId)
    ("TEAMS_MESSAGE" . selectedMessageId)
    ("TEAMS_MEETING_START" . meetingStart)
    ("TEAMS_MEETING_END" . meetingEnd)
    ("TEAMS_PARTICIPANTS" . participants)
    ("TEAMS_URL" . sourceUrl))
  "Org properties copied from a Teams capture context.")

(defun teams4e--org-link (url description)
  "Return an Org link for URL with readable DESCRIPTION."
  (when (and (stringp url) (not (string-empty-p url)))
    (format "[[%s][%s]]"
            (replace-regexp-in-string "\\]" "%5D" url t t)
            (replace-regexp-in-string "\\]" "\\\\]"
                                      (or description "Microsoft Teams") t t))))

(defun teams4e--org-indent-text (text)
  "Indent plain TEXT so message content cannot become Org headings."
  (mapconcat (lambda (line) (concat "  " line))
             (string-lines (or text "")) "\n"))

(defun teams4e--message-org (message)
  "Return MESSAGE as a source-linked Org subtree."
  (let* ((sender (teams4e--message-sender message))
         (created (or (teams4e--get message 'createdDateTime) "Unknown time"))
         (body (teams4e--message-body message))
         (url (teams4e--get message 'webUrl))
         (message-id (teams4e--get message 'id))
         (reference (teams4e--message-reference message))
         (reactions (teams4e--reaction-summary message))
         attachments)
    (dolist (attachment (teams4e--get message 'attachments))
      (unless (teams4e--reference-attachment-p attachment)
        (let ((name (or (teams4e--get attachment 'name) "Attachment"))
              (attachment-url
               (or (teams4e--get attachment 'contentUrl)
                   (teams4e--get attachment 'webUrl))))
          (push (or (teams4e--org-link attachment-url name) name)
                attachments))))
    (concat
     (format "*** %s - %s\n" (teams4e--format-date created t) sender)
     (when (or message-id url)
       (concat ":PROPERTIES:\n"
               (when message-id
                 (format ":TEAMS_MESSAGE: %s\n"
                         (teams4e--capture-one-line message-id)))
               (when url (format ":TEAMS_URL: %s\n" url))
               ":END:\n"))
     (when url
       (concat (teams4e--org-link url "Open this message") "\n\n"))
     (when reference
       (let ((quoted-sender
              (or (teams4e--dig reference 'messageSender 'user 'displayName)
                  "Quoted message"))
             (preview (or (teams4e--get reference 'messagePreview) "")))
         (concat "Quoted from " quoted-sender ":\n"
                 (teams4e--org-indent-text
                  (teams4e--html-to-text preview))
                 "\n\n")))
     (teams4e--org-indent-text
      (if (string-empty-p body) "[Empty message]" body))
     "\n"
     (when attachments
       (concat "\nAttachments: " (string-join (nreverse attachments) ", ")
               "\n"))
     (when (and reactions (not (string-empty-p reactions)))
       (format "\nReactions: %s\n" reactions))
     "\n")))

(defun teams4e--summary-org-entry (context &optional message)
  "Return a compact, actionable Org capture for CONTEXT and last MESSAGE."
  (let* ((title (or (teams4e--capture-context-property context 'title)
                    "Teams conversation"))
         (type (teams4e--capture-context-property
                context 'conversationType))
         (source-url (teams4e--capture-context-property context 'sourceUrl))
         (updated (teams4e--capture-context-property context 'updated))
         (participants
          (teams4e--capture-context-property context 'participants))
         (meeting-start
          (teams4e--capture-context-property context 'meetingStart))
         (meeting-end
          (teams4e--capture-context-property context 'meetingEnd))
         (sender (and message (teams4e--message-sender message)))
         (body (and message (teams4e--message-body message)))
         (preview
          (and (stringp body)
               (truncate-string-to-width
                (replace-regexp-in-string "[\n\r\t ]+" " " body)
                800 nil nil "..."))))
    (concat
     "* Teams: " title "\n"
     ":PROPERTIES:\n"
     (format ":CAPTURED: %s\n" (format-time-string "[%Y-%m-%d %a %H:%M]"))
     (mapconcat
      (lambda (mapping)
        (when-let ((value
                    (teams4e--capture-context-property
                     context (cdr mapping))))
          (format ":%s: %s\n" (car mapping) value)))
      teams4e--capture-property-map "")
     ":END:\n\n"
     (when source-url
       (concat (teams4e--org-link source-url "Open in Microsoft Teams")
               "\n\n"))
     (when type (format "- Type :: %s\n" type))
     (when updated
       (format "- Last activity :: %s\n"
               (or (teams4e--format-meeting-time updated) updated)))
     (when meeting-start
       (format "- Meeting :: %s%s\n"
               (or (teams4e--format-meeting-time meeting-start)
                   meeting-start)
               (if meeting-end
                   (format " - %s"
                           (or (teams4e--format-meeting-time meeting-end)
                               meeting-end))
                 "")))
     (when participants (format "- Participants :: %s\n" participants))
     (when (or sender (and preview (not (string-empty-p preview))))
       (concat "\n** Last message\n"
               (when sender
                 (format "%s%s\n" sender
                         (if updated
                             (format " - %s"
                                     (or (teams4e--format-meeting-time
                                          updated)
                                         updated))
                           "")))
               (when (and preview (not (string-empty-p preview)))
                 (concat preview "\n")))))))

(defun teams4e--start-summary-org-capture (context &optional message)
  "Start an editable compact Org capture for CONTEXT and last MESSAGE."
  (require 'org-capture)
  (let* ((file (teams4e--capture-file))
         (entry (teams4e--summary-org-entry context message))
         (org-capture-templates
          `(("A" "Teams action" entry (file ,file) "%i\n%?"
             :empty-lines 1))))
    (make-directory (file-name-directory file) t)
    (org-capture-string entry "A")
    (message "Teams action ready to capture in %s"
             (abbreviate-file-name file))))

(defun teams4e-capture-chat-summary (chat &optional message)
  "Capture compact CHAT metadata and its last or selected MESSAGE.

Meeting chats first resolve calendar time and participants when possible.  No
message-history request is made."
  (let ((message (or message (teams4e--get chat 'lastMessagePreview))))
    (if (and (teams4e--meeting-chat-p chat)
             (not (teams4e--get chat 'meetingContext))
             (not teams4e-offline-mode))
        (progn
          (message "Loading Teams meeting details for capture...")
          (teams4e--fetch-meeting-context
           chat
           (lambda (_context)
             (teams4e--start-summary-org-capture
              (teams4e--chat-capture-context chat message) message))))
      (teams4e--start-summary-org-capture
       (teams4e--chat-capture-context chat message) message))))

(defun teams4e--thread-org-entry (context messages)
  "Return complete CONTEXT and MESSAGES as one editable Org entry."
  (let* ((title (or (teams4e--capture-context-property context 'title)
                    "Teams conversation"))
         (source-url
          (teams4e--capture-context-property context 'sourceUrl))
         (conversation-url
          (teams4e--capture-context-property context 'conversationUrl))
         (type
          (teams4e--capture-context-property context 'conversationType))
         (team (teams4e--capture-context-property context 'teamName))
         (channel
          (teams4e--capture-context-property context 'channelName)))
    (concat
     "* Teams: " title "\n"
     ":PROPERTIES:\n"
     (format ":CAPTURED: %s\n" (format-time-string "[%Y-%m-%d %a %H:%M]"))
     (mapconcat
      (lambda (mapping)
        (when-let ((value
                    (teams4e--capture-context-property
                     context (cdr mapping))))
          (format ":%s: %s\n" (car mapping) value)))
      teams4e--capture-property-map "")
     ":END:\n\n"
     (when source-url
       (concat (teams4e--org-link
                source-url "Open selected item in Microsoft Teams")
               "\n"))
     (when (and conversation-url (not (equal source-url conversation-url)))
       (concat (teams4e--org-link
                conversation-url "Open the conversation")
               "\n"))
     "\n"
     "- Conversation :: " title "\n"
     (when type (format "- Type :: %s\n" type))
     (when team (format "- Team :: %s\n" team))
     (when channel (format "- Channel :: %s\n" channel))
     (when-let ((updated
                 (teams4e--capture-context-property context 'updated)))
       (format "- Last updated :: %s\n" updated))
     "\n** Transcript\n\n"
     (mapconcat #'teams4e--message-org
                (teams4e--normalize-messages messages) ""))))

(defun teams4e--start-thread-org-capture (context messages)
  "Start an editable Org capture for complete CONTEXT MESSAGES."
  (require 'org-capture)
  (let* ((file (teams4e--capture-file))
         (entry (teams4e--thread-org-entry context messages))
         (org-capture-templates
          `(("T" "Teams thread" entry (file ,file) "%i\n%?"
             :empty-lines 1))))
    (make-directory (file-name-directory file) t)
    (org-capture-string entry "T")
    (message "Complete Teams thread ready to capture in %s"
             (abbreviate-file-name file))))

(defun teams4e-capture-chat-thread (chat &optional message)
  "Fetch and start Org capture for complete CHAT around selected MESSAGE."
  (let ((context (teams4e--chat-capture-context chat message)))
    (message "Preparing complete Teams thread for Org capture...")
    (teams4e--run-json
     (teams4e--message-args chat t)
     (lambda (payload)
       (teams4e--start-thread-org-capture
        context (teams4e--payload-list payload))))))

(defun teams4e--capture-title (message)
  "Build a concise Org heading title from MESSAGE."
  (let* ((sender (teams4e--message-sender message))
         (body (replace-regexp-in-string
                "[\n\r\t ]+" " " (teams4e--message-body message)))
         (summary (truncate-string-to-width body 72 nil nil "...")))
    (if (string-empty-p summary) sender (format "%s: %s" sender summary))))

(defun teams4e--capture-entry (chat message file)
  "Append CHAT MESSAGE as an Org entry to FILE and return its marker."
  (require 'org)
  (make-directory (file-name-directory file) t)
  (let* ((buffer (find-file-noselect file))
         (context (teams4e--chat-capture-context chat message))
         (chat-url (or (teams4e--get message 'webUrl)
                       (teams4e--get chat 'webUrl)))
         marker)
    (with-current-buffer buffer
      (unless (derived-mode-p 'org-mode) (org-mode))
      (goto-char (point-max))
      (unless (bolp) (insert "\n"))
      (unless (= (point-min) (point-max)) (insert "\n"))
      (setq marker (copy-marker (point)))
      (insert "* " (teams4e--capture-title message) "\n")
      (org-entry-put nil "CAPTURED"
                     (teams4e--org-date
                      (or (teams4e--get message 'createdDateTime) "")))
      (org-entry-put nil "TEAMS_CREATED"
                     (teams4e--capture-one-line
                      (or (teams4e--get message 'createdDateTime) "")))
      (org-entry-put nil "TEAMS_SENDER"
                     (teams4e--message-sender message))
      (dolist (mapping teams4e--capture-property-map)
        (when-let ((value
                    (teams4e--capture-context-property
                     context (cdr mapping))))
          (org-entry-put nil (car mapping) value)))
      (when chat-url (org-entry-put nil "TEAMS_URL" chat-url))
      (org-end-of-meta-data t)
      (insert (teams4e--message-body message) "\n")
      (when chat-url
        (insert "\n[[" chat-url "][Open in Microsoft Teams]]\n"))
      (save-buffer))
    marker))

;;;###autoload
(defun teams4e-capture-message ()
  "Capture the Teams message at point into the configured Org inbox."
  (interactive)
  (unless (derived-mode-p 'teams4e-chat-mode)
    (user-error "Capture works from a Teams chat transcript"))
  (let ((message (teams4e-message-at-point))
        (chat teams4e--chat)
        (file (teams4e--capture-file)))
    (unless message (user-error "Move point onto a Teams message first"))
    (let ((marker (teams4e--capture-entry chat message file)))
      (pop-to-buffer (marker-buffer marker))
      (goto-char marker)
      (message "Captured Teams message in %s" (abbreviate-file-name file)))))

;; Short command names requested for day-to-day use.
(defalias 'teams #'teams4e-inbox)
(defalias 'teams-inbox #'teams4e-inbox)
(defalias 'teams-chat #'teams4e-chat)
(defalias 'teams-recent #'teams4e-recent)
(defalias 'teams-send #'teams4e-send)
(defalias 'teams-export-thread #'teams4e-export-thread)
(defalias 'teams-copy-thread-markdown
  #'teams4e-copy-thread-markdown)
(defalias 'teams-capture-message #'teams4e-capture-message)

(when teams4e--state-loaded
  (teams4e--schedule-snooze-wake))

(provide 'teams4e-ui)

;;; teams4e-ui.el ends here
