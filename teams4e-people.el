;;; teams4e-people.el --- Presence and one-person audio calls -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Presence is a projection on visible people, not another address book.
;; Keep the inbox, message text, kill ring and exports free of changing status.

;;; Code:
(require 'teams4e-advanced)
(require 'url-util)

(declare-function evil-local-set-key "evil-core" (state key def))
(defvar teams4e-presence-mode)
(defvar teams4e-presence--cache (make-hash-table :test #'equal))
(defvar teams4e-presence--account nil)
(defvar teams4e-presence--pending nil)
(defvar teams4e-presence--timer nil)
(defvar teams4e-presence--idle nil)
(defvar teams4e-presence--overlays nil)
(defvar teams4e-presence--blocked-until nil)
(defvar-local teams4e-people--profile-user nil)

(defun teams4e-people--members (chat)
  "Return identified contacts in CHAT, excluding the signed-in user."
  (let ((members (or (teams4e--chat-members chat) (teams4e--get chat 'members))))
    (cl-loop for member in members
             for person = (teams4e--participant-user member)
             when (and person (not (teams4e--recipient-self-p person)))
             collect person)))

(defun teams4e-people--peer (chat)
  "Return the single remote person in a direct CHAT, never a group guess."
  (when (eq (teams4e--chat-type-key chat) 'direct)
    (let* ((people (teams4e-people--members chat))
           (sender (teams4e--recipient-person
                    (teams4e--dig chat 'lastMessagePreview 'from 'user))))
      (cond ((and people (not (cdr people))) (car people))
            ((and sender (not (teams4e--recipient-self-p sender))) sender)))))

(defun teams4e-people--choose (people)
  "Choose exactly one of PEOPLE, or enter a single address."
  (let* ((pairs (teams4e--new-chat-person-pairs (seq-remove #'teams4e--recipient-self-p people)))
         (choice (string-trim (completing-read "Call one person (or email): " pairs)))
         (person (cdr (assoc choice pairs))))
    (or person (and (string-match-p "@" choice) (list (cons 'mail choice)))
        (user-error "Select one person or enter their email address"))))

(defun teams4e-people--call (person)
  "Open the native audio confirmation for one PERSON, never a group URL."
  (when (teams4e--recipient-self-p person) (user-error "Choose someone other than yourself"))
  (let ((address (or (teams4e--get person 'userPrincipalName) (teams4e--get person 'mail)))
        (id (teams4e--get person 'id)))
    (cond
     (teams4e-mock-mode (message "Mock Teams: no call placed"))
     (address
      (unless (and (teams4e--new-chat-email-p address)
                   (not (string-match-p "[[:cntrl:]]" address)))
        (user-error "A Teams call needs one valid sign-in address"))
      (teams4e--open-url-in-app
       (concat "https://teams.microsoft.com/l/call/0/0?users=" (url-hexify-string address))))
     (id
      (teams4e--require-online)
      (let ((account (teams4e--chat-directory-account-key)))
        (teams4e--run-json
         (list "teams" "user" "profile" "--userId" id)
         (lambda (profile)
           (if (and (equal account (teams4e--chat-directory-account-key))
                    (equal (teams4e--get profile 'id) id)
                    (or (teams4e--get profile 'userPrincipalName) (teams4e--get profile 'mail)))
               (teams4e-people--call profile)
             (message "No verified address for this person; no call opened"))))))
     (t (user-error "No address or directory ID for this person")))))

;;;###autoload
(defun teams4e-call-person (&optional choose)
  "Start one Teams audio call in the desktop client.
Use the direct chat peer, a participant row, an author name or a profile.
Elsewhere in a group, select one participant.  With prefix CHOOSE, pick
from all known people."
  (interactive "P")
  (let* ((chat (unless choose (teams4e--chat-at-point)))
         (author (and (not choose) (derived-mode-p 'teams4e-chat-mode 'teams4e-channel-thread-mode)
                      (get-text-property (point) 'teams4e-presence-user)))
         (person (unless choose
                   (cond
                    (teams4e-people--profile-user)
                    ((derived-mode-p 'teams4e-people-mode)
                     (or (get-text-property (line-beginning-position) 'teams4e-person)
                         (user-error "Choose a participant row with an address or directory ID")))
                    ((and chat (teams4e-people--peer chat)))
                    ((and author (not (equal author teams4e--connected-user-id)))
                     (or (and chat (seq-find (lambda (user) (equal author (teams4e--get user 'id)))
                                             (teams4e-people--members chat)))
                         (list (cons 'id author))))))))
    (teams4e-people--call
     (or person
         (teams4e-people--choose
          (or (and chat (teams4e-people--members chat))
              (teams4e--known-recipient-users)))))))

(defun teams4e-people-call-invite (event)
  "Choose one organizer or guest from EVENT for a Teams audio call."
  (let ((people
         (cl-loop for guest in (cons (teams4e--get event 'organizer)
                                     (teams4e--get event 'attendees))
                  for mail = (teams4e--dig guest 'emailAddress 'address)
                  when (and mail (not (equal (teams4e--get guest 'type) "resource")))
                  collect (list (cons 'mail mail)
                                (cons 'displayName (teams4e--dig guest 'emailAddress 'name))))))
    (let ((address (get-text-property (line-beginning-position) 'teams4e-guest-address)))
      (teams4e-people--call
       (if address
           (or (seq-find (lambda (person) (equal address (teams4e--get person 'mail))) people)
               (user-error "Guest list changed; reopen the invitation"))
         (teams4e-people--choose (teams4e--merge-recipient-users people)))))))

(defun teams4e-presence--label (row)
  "Return a short label, readable description and face for a Graph ROW."
  (let ((activity (teams4e--get row 'activity))
        (available (teams4e--get row 'availability)))
    (cond
     ((or (equal activity "OutOfOffice") (equal available "OutOfOffice")
          (eq (teams4e--dig row 'outOfOfficeSettings 'isOutOfOffice) t))
      '("OOO" "Out of office" font-lock-constant-face))
     ((equal available "Offline") '("Off" "Offline" shadow))
     ((equal activity "InACall") '("Call" "In a call" warning))
     ((equal activity "InAMeeting") '("In mtg" "In a meeting" warning))
     ((equal activity "Presenting") '("On air" "Presenting" warning))
     ((equal available "DoNotDisturb") '("DND" "Do not disturb" warning))
     ((equal activity "Focusing") '("Focus" "Focusing" warning))
     ((equal available "Available") '("Avail" "Available" success))
     ((equal available "Busy") '("Busy" "Busy" warning))
     ((equal available "Away") '("Away" "Away" shadow))
     ((equal available "BeRightBack") '("BRB" "Be right back" shadow))
     (t '("?" "Unknown" shadow)))))

(defun teams4e-presence--clear ()
  (mapc #'delete-overlay teams4e-presence--overlays)
  (setq teams4e-presence--overlays nil))

(defun teams4e-presence--decorate (start end row direct window)
  "Show ROW in place of the Direct label or next to an author's name."
  (pcase-let ((`(,short ,full ,face) (teams4e-presence--label row))
              (overlay (make-overlay start end)))
    (overlay-put overlay 'evaporate t)
    (overlay-put overlay 'window window)
    (overlay-put overlay 'help-echo full)
    (if direct
        (overlay-put overlay 'display (propertize (format "%-6s" short) 'face face))
      (overlay-put overlay 'after-string (propertize (concat "  " full) 'face face)))
    (push overlay teams4e-presence--overlays)))

(defun teams4e-presence--visible (now)
  "Decorate from fresh data and return IDs missing at NOW in visible windows."
  (teams4e-presence--clear)
  (let (missing)
    (dolist (window (cl-loop for frame in (visible-frame-list)
                             append (window-list frame 'nomini)))
      (with-current-buffer (window-buffer window)
        (when (derived-mode-p 'teams4e-chat-mode 'teams4e-recent-mode
                              'teams4e-people-mode 'teams4e-channel-thread-mode)
          (let* ((direct (derived-mode-p 'teams4e-recent-mode))
                 (prop (if direct 'teams4e-presence-chat 'teams4e-presence-user))
                 (from (window-start window))
                 (limit (or (window-end window t) from)))
            (while (< from limit)
              (let* ((value (get-text-property from prop))
                     (end (next-single-property-change from prop nil limit))
                     (id (if direct
                             (when-let ((chat (and value (if (stringp value)
                                                             (teams4e--find-chat value)
                                                           value))))
                               (teams4e--get (teams4e-people--peer chat) 'id))
                           value))
                     (entry (gethash id teams4e-presence--cache)))
                (when (and (stringp id) (not (string-blank-p id)))
                  (if (and entry (< now (car entry)))
                      (teams4e-presence--decorate from end (cdr entry) direct window)
                    (push id missing)))
                (setq from end)))))))
    (delete-dups missing)))

(defun teams4e-presence--update ()
  "Coalesce visible people into a single nonblocking, account-scoped lookup."
  (when teams4e-presence-mode
    (let ((account (list (teams4e--chat-directory-account-key) teams4e-mock-mode))
          (now (float-time)))
      (unless (equal account teams4e-presence--account)
        (clrhash teams4e-presence--cache)
        (setq teams4e-presence--pending nil teams4e-presence--blocked-until nil
              teams4e-presence--account account))
      (maphash (lambda (id entry)
                 (when (<= (car entry) now) (remhash id teams4e-presence--cache)))
               teams4e-presence--cache)
      (let ((ids (seq-take (teams4e-presence--visible now) 650))
            (token (make-symbol "presence")))
        (when (and ids (not teams4e-offline-mode) (not teams4e-presence--pending)
                   (not (and teams4e-presence--blocked-until
                             (< now teams4e-presence--blocked-until))))
          (setq teams4e-presence--pending token)
          (cl-labels
              ((failed (_status _detail)
                 (when (eq token teams4e-presence--pending)
                   (setq teams4e-presence--pending nil
                         teams4e-presence--blocked-until (+ (float-time) 300))
                   (message "Presence unavailable. Check backend and Presence.Read.All access"))))
            (condition-case nil
                (teams4e--run-json
                 (append '("teams" "user" "presence" "batch")
                         (cl-mapcan (lambda (id) (list "--userId" id)) ids))
                 (lambda (payload)
                   (when (eq token teams4e-presence--pending)
                     (setq teams4e-presence--pending nil)
                     (when (equal account (list (teams4e--chat-directory-account-key)
                                                teams4e-mock-mode))
                       (let ((until (+ (float-time) 90)))
                         (dolist (id ids) (puthash id (list until) teams4e-presence--cache))
                         (dolist (row (teams4e--payload-list payload))
                           (let ((id (teams4e--get row 'id)))
                             (when (member id ids)
                               (puthash id (cons until row) teams4e-presence--cache)))))
                       (teams4e-presence--visible (float-time)))))
                 #'failed)
              (error (failed nil nil)))))))))

;;;###autoload
(define-minor-mode teams4e-presence-mode
  "Toggle availability on direct chats, message authors and participants.
Uses the current account's Presence.Read.All access. No statuses go to disk."
  :global t :group 'teams4e
  (dolist (timer (list teams4e-presence--timer teams4e-presence--idle))
    (when (timerp timer) (cancel-timer timer)))
  (setq teams4e-presence--pending nil teams4e-presence--blocked-until nil)
  (clrhash teams4e-presence--cache)
  (teams4e-presence--clear)
  (when teams4e-presence-mode
    (teams4e-presence--update)
    (setq teams4e-presence--timer (run-at-time 90 90 #'teams4e-presence--update)
          teams4e-presence--idle (run-with-idle-timer 0.6 t #'teams4e-presence--update))))

(defvar teams4e-people-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "v") #'teams4e-call-person)
    (define-key map (kbd "S") #'teams4e-presence-mode)
    (define-key map (kbd "j") #'next-line)
    (define-key map (kbd "k") #'previous-line)
    map))

(define-derived-mode teams4e-people-mode special-mode "Teams People"
  "Inspect presence or call a participant in Teams."
  (setq-local header-line-format " Teams   v Call person    S Presence    q Back")
  (when (fboundp 'evil-local-set-key)
    (dolist (state '(normal motion))
      (dolist (key '("v" "S" "j" "k" "q"))
        (evil-local-set-key state (kbd key) (lookup-key teams4e-people-mode-map (kbd key)))))))

(defun teams4e-people--profile (user)
  "Show USER immediately. A missing presence permission must not hide the profile."
  (let ((buffer (get-buffer-create "*Teams Person*")))
    (with-current-buffer buffer
      (teams4e-people-mode)
      (setq teams4e-people--profile-user user)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (propertize (or (teams4e--get user 'displayName) "Teams user")
                            'face '(:height 1.3 :weight bold)) "\n\n")
        (dolist (field '((mail . "Email") (userPrincipalName . "UPN") (jobTitle . "Title")
                         (department . "Department") (officeLocation . "Office")))
          (when-let ((value (teams4e--get user (car field))))
            (insert (format "%-12s %s\n" (cdr field) value))))
        (insert "Presence     " (if teams4e-offline-mode "Offline mode" "Checking..."))
        (goto-char (point-min))))
    (pop-to-buffer buffer)
    (unless teams4e-offline-mode
      (cl-labels ((show (label)
                    (when (and (buffer-live-p buffer)
                               (eq user (buffer-local-value 'teams4e-people--profile-user buffer)))
                      (with-current-buffer buffer
                        (let ((inhibit-read-only t))
                          (save-excursion
                            (goto-char (point-max))
                            (delete-region (+ (line-beginning-position) 13) (point-max))
                            (insert label)))))))
        (teams4e--run-json
         (list "teams" "user" "presence" "--userId" (teams4e--get user 'id))
         (lambda (row) (show (cadr (teams4e-presence--label row))))
         (lambda (&rest _) (show "Unavailable")))))))

(provide 'teams4e-people)
;;; teams4e-people.el ends here
