;;; teams4e-calendar-plan.el --- Plan from the loaded calendar -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; One reusable view into the agenda.  Only event IDs and time coordinates
;; survive rendering.  Reads, drafts and mutations belong to the agenda.

;;; Code:
(require 'teams4e-calendar-ui)
(require 'teams4e-calendar-create)

(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-local-set-key "evil-core" (state key def))
(declare-function evil-make-overriding-map "evil-core" (keymap &optional state copy))
(declare-function teams4e-calendar-weekline--render "teams4e-calendar-weekline" (&optional target))
(declare-function teams4e-calendar-weekline--move "teams4e-calendar-weekline" (step by-day))
(declare-function teams4e-calendar-weekline--review "teams4e-calendar-weekline" ())
(declare-function teams4e-calendar-weekline--shift "teams4e-calendar-weekline" (direction))

(defconst teams4e-calendar-plan--name "*Teams Calendar Plan*")
(defvar-local teams4e-calendar-plan--view nil)
(defvar-local teams4e-calendar-plan--range nil)
(defvar-local teams4e-calendar-plan--resume nil)
(defvar-local teams4e-calendar-plan--all-hours nil)

(defface teams4e-calendar-plan-free
  '((((class color) (min-colors 88) (background dark))
     :foreground "#a5debc" :background "#1e3931")
    (((class color) (min-colors 88) (background light))
     :foreground "#236440" :background "#e1f3e8")
    (t :inherit success))
  "Unoccupied half hours in the working day." :group 'teams4e-calendar)

(defface teams4e-calendar-plan-busy
  '((((class color) (background dark)) :background "#233952")
    (((class color) (background light)) :background "#dfecf8"))
  "Occupied cells, behind availability-specific text." :group 'teams4e-calendar)

(defface teams4e-calendar-plan-clash
  '((((class color) (background dark)) :background "#563226")
    (((class color) (background light)) :background "#ffe1cd"))
  "Simultaneous appointments in the time grid." :group 'teams4e-calendar)

(defun teams4e-calendar-plan--owner ()
  "Return the live agenda for this view."
  (let ((owner (if (derived-mode-p 'teams4e-calendar-mode)
                   (current-buffer) teams4e-calendar--owner)))
    (unless (and (buffer-live-p owner)
                 (with-current-buffer owner (derived-mode-p 'teams4e-calendar-mode)))
      (user-error "Open the calendar agenda first"))
    owner))

(defun teams4e-calendar-plan--title (event)
  (teams4e-calendar--line (or (teams4e--get event 'subject) "(Untitled)")))

(defun teams4e-calendar-plan--times (start end)
  (format "%s-%s" (format-time-string "%H:%M" start)
          (if (equal "00:00" (format-time-string "%H:%M" end))
              "24:00" (format-time-string "%H:%M" end))))

(defun teams4e-calendar-plan--days ()
  "Return the local dates of the agenda range, including nonworking days."
  (pcase-let ((`(,day ,end) (teams4e-calendar--range)) (days nil))
    (while (time-less-p day end)
      (push day days)
      (setq day (teams4e-calendar--midnight day 1)))
    (nreverse days)))

(defun teams4e-calendar-plan--overlaps (rows start end)
  (seq-filter (lambda (row) (and (< (car row) end) (> (cadr row) start))) rows))

(defun teams4e-calendar-plan--column (day)
  "Index half hours by local wall time on DAY, in the owning agenda.
Omit skipped or repeated clock slots instead of guessing a DST offset."
  (let* ((teams4e-calendar-free-gap-minutes 1)
         (gaps (teams4e-calendar--free-gaps day))
         (end (float-time (teams4e-calendar--midnight day 1)))
         (blocks (teams4e-calendar--busy-intervals day end))
         (clashes (teams4e-calendar--conflicts day))
         (slots (make-vector 48 nil))
         (time (float-time day)))
    (while (< time end)
      (let* ((parts (decode-time time))
             (index (+ (* 2 (nth 2 parts)) (/ (nth 1 parts) 30)))
             (until (+ time 1800))
             (gap (seq-find (lambda (row) (and (<= (car row) time)
                                               (>= (cadr row) until))) gaps)))
        (aset slots index
              (if (or (aref slots index) (> until end)
                      (not (equal (format-time-string "%z" time)
                                  (format-time-string "%z" until))))
                  'dst
                (list time (and gap (cadr gap))
                      (teams4e-calendar-plan--overlaps blocks time until)
                      (teams4e-calendar-plan--overlaps clashes time until)))))
      (setq time (+ time 1800)))
    slots))

(defun teams4e-calendar-plan--cell (day index cells width first-index)
  "Insert one fixed-width entry from CELLS at DAY and half-hour INDEX."
  (pcase-let* ((cell (aref cells index))
               (previous (and (> index 0) (aref cells (1- index))))
               (prior (and (consp previous) (nth 2 previous)))
               (`(,time ,end ,active ,clash) (and (consp cell) cell))
               (now (float-time))
               (current (and time (<= time now) (< now (+ time 1800))))
               (free-end (and end (>= time now) end))
               (ids (mapcar (lambda (row) (teams4e--get (nth 2 row) 'id)) active))
               (event (nth 2 (car active)))
               (whole-day (and event (not (cdr ids)) (teams4e--get event 'isAllDay)))
               (continuation (and (> index first-index) event (not (cdr prior))
                                  (eq event (nth 2 (car prior)))))
               (title (cond ((not time) "DST")
                            (clash (format "!%d clash" (length ids)))
                            ((cdr ids) (format "%d events" (length ids)))
                            ((and continuation (or whole-day (> (cadar active) (+ time 1800)))) "|")
                            (continuation
                             (concat "| " (format-time-string "%H:%M" (cadar active))))
                            (event (teams4e-calendar-plan--title event))
                            ((and free-end (consp previous) (>= (car previous) now)
                                  (equal free-end (cadr previous))) ".")
                            (free-end (concat (teams4e-calendar--duration-label (- free-end time)) " free"))
                            (t "")))
               (face (cond (clash '(teams4e-calendar-conflict teams4e-calendar-plan-clash))
                           (whole-day '(font-lock-constant-face teams4e-calendar-plan-busy))
                           (event (list (cadr (teams4e-calendar--availability event))
                                        'teams4e-calendar-plan-busy))
                           (free-end 'teams4e-calendar-plan-free) (t 'shadow)))
               (info (cond
                      (active (mapconcat
                               (lambda (row)
                                 (concat (if (teams4e--get (nth 2 row) 'isAllDay) "All day"
                                           (teams4e-calendar-plan--times (car row) (cadr row)))
                                         " " (teams4e-calendar-plan--title (nth 2 row))))
                               active "  |  "))
                      (free-end (concat (teams4e-calendar-plan--times time free-end)
                                        (format "  Free for %d min" (/ (- free-end time) 60))))
                      (end "Start time has passed")
                      (time "Outside working hours")
                      (t "Clock change: check the agenda"))))
    (insert (propertize
             (truncate-string-to-width (if current (concat "NOW " title) title)
                                       width 0 ?\s "..")
             'face (if current
                       (cons '(:weight bold :underline t) (ensure-list face))
                     face)
             'mouse-face 'highlight
             'help-echo (concat (format-time-string "%a %d %b  " day)
                                (when (and time active) (format-time-string "%H:%M  |  " time))
                                info)
             'teams4e-calendar-item (list 'grid day index)
             'teams4e-calendar-day-time day 'teams4e-calendar-plan-ids ids
             'teams4e-calendar-row-start time
             'teams4e-calendar-event (and (not (cdr ids)) (car ids))
             'teams4e-calendar-plan-slot (when free-end (list 'slot day time free-end)))
            " ")))

(defun teams4e-calendar-plan--hours (owner days)
  "Include timed meetings beyond business hours, without offering off-hours gaps."
  (if teams4e-calendar-plan--all-hours '(0 . 24)
    (with-current-buffer owner
      (let ((first (car teams4e-calendar-work-hours))
            (last (cdr teams4e-calendar-work-hours)))
        (dolist (day days)
          (let ((end (teams4e-calendar--midnight day 1)))
            (pcase-dolist (`(,a ,b ,event) (teams4e-calendar--busy-intervals day end))
              (unless (teams4e--get event 'isAllDay)
                (setq first (min first (nth 2 (decode-time a)))
                      last (max last (1+ (nth 2 (decode-time (- b 0.001))))))))))
        (cons first last)))))

(defun teams4e-calendar-plan--grid (days anchor hours)
  "Display as many of DAYS as fit, keeping ANCHOR's date visible."
  (let* ((owner teams4e-calendar--owner)
         (room (- (window-body-width (get-buffer-window (current-buffer) t)) 7))
         (count (max 1 (min 7 (length days) (/ room 14))))
         (width (max 6 (min 24 (1- (/ room count)))))
         (offset (or (seq-position days (nth 1 anchor) #'equal) 0))
         (page (seq-take (nthcdr (min (- (length days) count) (* count (/ offset count))) days)
                         count))
         (columns (with-current-buffer owner (mapcar #'teams4e-calendar-plan--column page))))
    (unless (and (<= 0 (car hours)) (< (car hours) (cdr hours)) (<= (cdr hours) 24))
      (user-error "Check teams4e-calendar-work-hours"))
    (insert "       ")
    (dolist (day page)
      (insert (propertize (format (format "%%-%ds " width) (format-time-string "%a %d %b" day))
                          'face (if (equal (format-time-string "%F" day) (format-time-string "%F"))
                                    '(:inherit teams4e-calendar-busy :weight bold :underline t)
                                  'bold))))
    (insert "\n")
    (cl-loop for i from (* 2 (car hours)) below (* 2 (cdr hours)) do
             (insert (propertize (format "%02d:%02d  " (/ i 2) (* 30 (% i 2)))
                                 'face (if (cl-evenp i) 'bold 'shadow)))
             (cl-mapc (lambda (day cells)
                        (teams4e-calendar-plan--cell day i cells width (* 2 (car hours))))
                      page columns)
             (insert "\n"))
    (insert (propertize "\n  ! overlap   | until   + meeting   B focus   z 24h   [ ] range\n"
                        'face 'shadow))))

(defun teams4e-calendar-plan--row (event day key &optional detail)
  "Insert an actionable row pointing to EVENT on DAY."
  (let* ((start (point))
         (id (teams4e--get event 'id))
         (organizer (teams4e--dig event 'organizer 'emailAddress 'name))
         (status (pcase (teams4e-calendar--summary-group event)
                   ('unanswered "Needs reply") ('tentative "Tentative")
                   (_ (teams4e-calendar--status event)))))
    (insert "  " (propertize (format "%-13s" (teams4e-calendar--time-label event day))
                             'face (cadr (teams4e-calendar--availability event)))
            "  " (propertize (teams4e-calendar-plan--title event) 'face 'bold)
            (if detail (propertize detail 'face 'teams4e-calendar-conflict) "") "\n"
            (propertize (concat "                 " status
                                (when (and organizer (not (teams4e--get event 'isOrganizer)))
                                  (concat "  |  " (teams4e-calendar--line organizer)))
                                "\n") 'face 'shadow))
    (add-text-properties start (point)
                         (list 'teams4e-calendar-item (list key id)
                               'teams4e-calendar-event id 'teams4e-calendar-day-time day
                               'mouse-face 'highlight))))

(defun teams4e-calendar-plan--decisions (days)
  "Show upcoming exact conflicts or prioritize invitations across DAYS."
  (let* ((now (float-time))
         (segments (with-current-buffer teams4e-calendar--owner
                     (seq-filter (lambda (row) (> (cadr row) now))
                                 (cl-mapcan #'teams4e-calendar--conflicts days))))
         (totals (make-hash-table :test #'equal))
         (clashes (eq teams4e-calendar-plan--view 'clashes)))
    (dolist (segment segments)
      (pcase-let* ((`(,start ,end ,events) segment)
                   (day (teams4e-calendar--midnight start))
                   (remaining (- end (max now start))))
        (when clashes
          (insert (propertize
                   (format "\n%s   %s   %d min%s   |   %d events\n"
                           (format-time-string "%a %d %b" day)
                           (teams4e-calendar-plan--times start end)
                           (ceiling (/ remaining 60)) (if (< start now) " left" "")
                           (length events))
                   'face 'teams4e-calendar-conflict)))
        (dolist (event events)
          (cl-incf (gethash (teams4e--get event 'id) totals 0) remaining)
          (when clashes (teams4e-calendar-plan--row event day start)))))
    (if clashes
        (unless segments (insert "No upcoming conflicts in this range.\n"))
      (let ((groups (make-vector 3 nil))
            (events (buffer-local-value 'teams4e-calendar--events teams4e-calendar--owner)))
        (dolist (event events)
          (let ((group (teams4e-calendar--summary-group event))
                (start (teams4e-calendar--time event 'start))
                (end (teams4e-calendar--time event 'end))
                (overlap (gethash (teams4e--get event 'id) totals)))
            (when (and (memq group '(unanswered tentative)) (teams4e--get event 'attendees)
                       (or (not (assq 'responseRequested event)) (teams4e--get event 'responseRequested))
                       start end (> (float-time end) now)
                       (time-less-p start (teams4e-calendar--midnight (car (last days)) 1))
                       (time-less-p (car days) end))
              (push (list (float-time start) event overlap)
                    (aref groups (cond ((eq group 'tentative) 2) (overlap 0) (t 1)))))))
        (unless (seq-some #'identity groups) (insert "No upcoming invitations to review.\n"))
        (cl-mapc
         (lambda (group label)
           (when group
             (insert (propertize (format "\n%s (%d)\n" label (length group)) 'face 'bold))
             (let (last)
               (dolist (row (sort group (lambda (a b) (< (car a) (car b)))))
                 (pcase-let* ((`(,time ,event ,overlap) row)
                              (day (teams4e-calendar--midnight time)))
                   (unless (equal day last)
                     (insert (propertize (format-time-string "%a %d %b\n" day)
                                         'face 'font-lock-keyword-face))
                     (setq last day))
                   (teams4e-calendar-plan--row
                    event day 'invite
                    (when overlap (format "   ! %d min overlap" (ceiling (/ overlap 60))))))))))
         (append groups nil) '("Needs reply: conflicts" "Needs reply" "Tentative"))))))

(defun teams4e-calendar-plan--item ()
  (get-text-property (point) 'teams4e-calendar-item))

(defun teams4e-calendar-plan--grid-key (time)
  (let ((parts (decode-time time)))
    (list 'grid (teams4e-calendar--midnight time)
          (+ (* 2 (nth 2 parts)) (/ (nth 1 parts) 30)))))

(defun teams4e-calendar-plan--render (&optional target id)
  "Derive this view again, preferring TARGET or the selected event ID."
  (if (eq teams4e-calendar-plan--view 'weekline)
      (teams4e-calendar-weekline--render target)
    (teams4e-calendar-plan--render-standard target id)))

(defun teams4e-calendar-plan--render-standard (target id)
  (let* ((inhibit-read-only t)
         (teams4e-calendar--parsed-times (make-hash-table :test #'eq))
         (owner (teams4e-calendar-plan--owner))
         (grid (eq teams4e-calendar-plan--view 'grid))
         (key (or target (teams4e-calendar-plan--item) teams4e-calendar-plan--resume))
         (line (line-number-at-pos))
         (days (with-current-buffer owner (teams4e-calendar-plan--days)))
         (complete (with-current-buffer owner (teams4e-calendar-ui--complete-p)))
         (hours (and complete grid (teams4e-calendar-plan--hours owner days))))
    (when (and hours (eq (car-safe key) 'grid))
      (setq key (list 'grid (nth 1 key)
                      (max (* 2 (car hours)) (min (1- (* 2 (cdr hours))) (nth 2 key))))))
    (setq teams4e-calendar-plan--range (with-current-buffer owner (teams4e-calendar--key))
          teams4e-calendar-plan--resume (and (not complete) key)
          truncate-lines grid)
    (erase-buffer)
    (insert (propertize (format "%s   %s - %s   |   %s   |   Unfiltered\n"
                                (pcase teams4e-calendar-plan--view
                                  ('grid "Time grid") ('inbox "Invitations") (_ "Conflicts"))
                                (format-time-string "%d %b" (car days))
                                (format-time-string "%d %b" (car (last days)))
                                (buffer-local-value 'teams4e-calendar--name owner))
                        'face 'bold))
    (cond
     ((not complete)
      (insert (propertize (if (buffer-local-value 'teams4e-calendar--loading owner)
                              "Loading calendar...\n" "Incomplete calendar. Refresh with g.\n")
                          'face 'warning)))
     (grid (teams4e-calendar-plan--grid days key hours))
     (t (teams4e-calendar-plan--decisions days)))
    (goto-char (point-min))
    (unless (or target id) (forward-line (1- line)))
    (goto-char (or (teams4e-calendar--find-item key)
                   (and id (text-property-any (point-min) (point-max) 'teams4e-calendar-event id))
                   (text-property-not-all (point) (point-max) 'teams4e-calendar-item nil)
                   (previous-single-property-change (point-max) 'teams4e-calendar-item)
                   (point-min)))))

(defun teams4e-calendar-plan--describe-cell ()
  "Keep exact times and full titles readable even in narrow planning windows."
  (when (and (eq teams4e-calendar-plan--view 'grid)
             (memq this-command '(teams4e-calendar-plan-next teams4e-calendar-plan-previous
                                  teams4e-calendar-plan-left teams4e-calendar-plan-right)))
    (let ((info (get-text-property (point) 'help-echo))
          (message-log-max nil))
      (when (and info (> (string-width info) (- (window-body-width) 2)))
        (message "%s" (replace-regexp-in-string "  |  " "\n" info t t))))))

(defun teams4e-calendar-plan--sync ()
  "Recompute a visible projection after its owner refreshes or applies an action."
  (let ((owner (current-buffer)))
    (when-let ((buffer (get-buffer teams4e-calendar-plan--name)))
      (when (and (eq owner (buffer-local-value 'teams4e-calendar--owner buffer))
                 (get-buffer-window buffer t))
        (with-current-buffer buffer (teams4e-calendar-plan--render))))))

(defun teams4e-calendar-plan-quit ()
  "Return to the original agenda without moving its point."
  (interactive)
  (if (buffer-live-p teams4e-calendar--owner)
      (progn
        (pop-to-buffer-same-window teams4e-calendar--owner)
        (setq teams4e-calendar--active-plan nil))
    (quit-window)))

(defun teams4e-calendar-plan--open (owner view mode)
  "Display a single planning buffer in MODE for VIEW of OWNER."
  (with-current-buffer owner
    (add-hook 'teams4e-calendar--after-render-hook #'teams4e-calendar-plan--sync nil t))
  (pop-to-buffer-same-window (get-buffer-create teams4e-calendar-plan--name))
  (unless (eq major-mode mode) (funcall mode))
  (setq teams4e-calendar--owner owner teams4e-calendar-plan--view view
        teams4e-calendar-plan--resume nil)
  (let ((plan (current-buffer)))
    (with-current-buffer owner (setq teams4e-calendar--active-plan plan)))
  (goto-char (point-min)))

(defun teams4e-calendar-plan--show (view)
  (if (eq view teams4e-calendar-plan--view)
      (teams4e-calendar-plan-quit)
    (let* ((owner (teams4e-calendar-plan--owner))
           (id (get-text-property (point) 'teams4e-calendar-event))
           (time (or (get-text-property (point) 'teams4e-calendar-row-start)
                     (and id (teams4e-calendar--time (cadr (teams4e-calendar--context)) 'start))
                     (get-text-property (point) 'teams4e-calendar-day-time)
                     (buffer-local-value 'teams4e-calendar--date owner))))
      (teams4e-calendar-plan--open owner view #'teams4e-calendar-plan-mode)
      (teams4e-calendar-plan--render
       (when (eq view 'grid) (teams4e-calendar-plan--grid-key time))
       (and (eq view 'clashes) id)))))

;;;###autoload
(defun teams4e-calendar-planner ()
  "Toggle the local time grid for this agenda."
  (interactive)
  (teams4e-calendar-plan--show 'grid))

;;;###autoload
(defun teams4e-calendar-invitations ()
  "Review unanswered, conflicting and tentative invitations."
  (interactive)
  (teams4e-calendar-plan--show 'inbox))

;;;###autoload
(defun teams4e-calendar-clashes ()
  "Review exact upcoming overlap intervals and act on their events."
  (interactive)
  (teams4e-calendar-plan--show 'clashes))

(defun teams4e-calendar-plan--move (step &optional by-day)
  "Move STEP rows or, with BY-DAY, dates.  Never fetch on motion."
  (if (eq teams4e-calendar-plan--view 'weekline)
      (teams4e-calendar-weekline--move step by-day)
    (teams4e-calendar-plan--move-standard step by-day)))

(defun teams4e-calendar-plan--move-standard (step by-day)
  (let* ((key (teams4e-calendar-plan--item))
         (day (get-text-property (point) 'teams4e-calendar-day-time))
         (back (< step 0)))
    (if (eq (car-safe key) 'grid)
        (let* ((target-day (if by-day (teams4e-calendar--midnight day step) day))
               (target (list 'grid target-day (+ (nth 2 key) (if by-day 0 step))))
               (pos (teams4e-calendar--find-item target)))
          (cond (pos (goto-char pos))
                ((and by-day (with-current-buffer (teams4e-calendar-plan--owner)
                               (member target-day (teams4e-calendar-plan--days))))
                 (teams4e-calendar-plan--render target))))
      (let ((origin (point)) found)
        (while (and (not found) (zerop (forward-line step)) (not (eobp)))
          (let ((candidate (teams4e-calendar-plan--item)))
            (when (and candidate (not (equal key candidate))
                       (or (not by-day)
                           (not (equal day (get-text-property (point) 'teams4e-calendar-day-time)))))
              (when back
                (while (and (not (bobp)) (equal candidate (get-text-property
                                                            (1- (point)) 'teams4e-calendar-item)))
                  (forward-line -1)))
              (setq found (point)))))
        (goto-char (or found origin))))))

(defun teams4e-calendar-plan-next () (interactive) (teams4e-calendar-plan--move 1))
(defun teams4e-calendar-plan-previous () (interactive) (teams4e-calendar-plan--move -1))
(defun teams4e-calendar-plan-right () (interactive) (teams4e-calendar-plan--move 1 t))
(defun teams4e-calendar-plan-left () (interactive) (teams4e-calendar-plan--move -1 t))

(defun teams4e-calendar-plan-refresh ()
  "Refresh the owning agenda once."
  (interactive)
  (with-current-buffer (teams4e-calendar-plan--owner) (teams4e-calendar-refresh)))

(defun teams4e-calendar-plan-toggle-hours ()
  "Switch between a full 24-hour grid and business hours plus timed meetings."
  (interactive)
  (setq teams4e-calendar-plan--all-hours (not teams4e-calendar-plan--all-hours))
  (teams4e-calendar-plan--render))

(defun teams4e-calendar-plan--navigate (command)
  "Run agenda navigation COMMAND without leaving the current planning view."
  (let ((owner (teams4e-calendar-plan--owner))
        (index (nth 2 (teams4e-calendar-plan--item)))
        (grid (eq teams4e-calendar-plan--view 'grid)))
    (with-current-buffer owner (call-interactively command))
    (let ((date (buffer-local-value 'teams4e-calendar--date owner)))
      (teams4e-calendar-plan--render
       (cond ((eq teams4e-calendar-plan--view 'weekline)
              (list 'line (teams4e-calendar--midnight date) nil (float-time date)))
             (grid
              (if (and index (not (eq command #'teams4e-calendar-today)))
                  (list 'grid (teams4e-calendar--midnight date) index)
                (teams4e-calendar-plan--grid-key date))))))))

(defun teams4e-calendar-plan-today ()
  (interactive) (teams4e-calendar-plan--navigate #'teams4e-calendar-today))
(defun teams4e-calendar-plan-date ()
  (interactive) (teams4e-calendar-plan--navigate #'teams4e-calendar-goto-date))
(defun teams4e-calendar-plan-later ()
  (interactive)
  (if (eq teams4e-calendar-plan--view 'weekline)
      (teams4e-calendar-weekline--shift 1)
    (teams4e-calendar-plan--navigate #'teams4e-calendar-next-period)))
(defun teams4e-calendar-plan-earlier ()
  (interactive)
  (if (eq teams4e-calendar-plan--view 'weekline)
      (teams4e-calendar-weekline--shift -1)
    (teams4e-calendar-plan--navigate #'teams4e-calendar-previous-period)))

(defun teams4e-calendar-plan-find-free ()
  "Pick an exact opening, including one between half hours, in the agenda."
  (interactive)
  (let ((owner (teams4e-calendar-plan--owner)))
    (with-current-buffer owner (call-interactively #'teams4e-calendar-find-free-slot))
    (teams4e-calendar-plan-quit)
    (teams4e-calendar--center)))

(defun teams4e-calendar-plan-draft (&optional minutes)
  "Draft a meeting at this free cell, or MINUTES of focus time."
  (interactive)
  (let ((slot (get-text-property (point) 'teams4e-calendar-plan-slot))
        (range teams4e-calendar-plan--range))
    (unless slot (user-error "Choose an opening in the planner"))
    (with-current-buffer (teams4e-calendar-plan--owner)
      (let ((teams4e-calendar-free-gap-minutes 1))
        (unless (and (equal range (teams4e-calendar--key))
                     (seq-some (lambda (gap) (and (<= (car gap) (nth 2 slot))
                                                  (>= (cadr gap) (nth 3 slot))))
                               (teams4e-calendar--free-gaps (nth 1 slot))))
          (user-error "Availability changed; check the slot again")))
      (if (not minutes) (teams4e-calendar-create slot)
        (unless (and (> minutes 0)
                     (<= (+ (teams4e-calendar--usable-slot-start (nth 2 slot)) (* 60 minutes))
                         (nth 3 slot)))
          (user-error "Focus time must fit before the next busy period"))
        (teams4e-calendar-compose--focus-draft minutes slot)))))

(defun teams4e-calendar-plan-focus ()
  "Draft a focus block starting at this free cell."
  (interactive)
  (teams4e-calendar-plan-draft
   (read-number "Focus block (minutes): "
                (or (get-text-property (point) 'teams4e-calendar-plan-minutes)
                    teams4e-calendar-focus-duration))))

(defun teams4e-calendar-plan--choose-id ()
  "Resolve a multi-event cell once, rejecting changes during completion."
  (let ((ids (get-text-property (point) 'teams4e-calendar-plan-ids)))
    (when (cdr ids)
      (let* ((cell (teams4e-calendar-plan--item))
             (day (nth 1 cell))
             (range (teams4e-calendar-ui--context-key))
             (choices
              (cl-loop for id in ids for i from 1
                       for event = (let ((teams4e-calendar--event-id id))
                                     (cadr (teams4e-calendar--context)))
                       for by = (teams4e--dig event 'organizer 'emailAddress 'name)
                       collect (cons (format "%d. %s  %s%s" i
                                             (teams4e-calendar--time-label event day)
                                             (teams4e-calendar-plan--title event)
                                             (if by (concat "  /  " (teams4e-calendar--line by)) ""))
                                     id)))
             (choice (completing-read "Which event? " choices nil t)))
        (unless (and (equal range (teams4e-calendar-ui--context-key))
                     (equal cell (teams4e-calendar-plan--item))
                     (equal ids (get-text-property (point) 'teams4e-calendar-plan-ids)))
          (user-error "The selected calendar slot changed; choose again"))
        (or (cdr (assoc choice choices)) (user-error "Choose an invitation"))))))

(defun teams4e-calendar-plan-activate ()
  "Read a meeting, choose among multiple events or draft in a free slot."
  (interactive)
  (cond ((get-text-property (point) 'teams4e-calendar-move)
         (teams4e-calendar-weekline--review))
        ((get-text-property (point) 'teams4e-calendar-plan-slot)
         (teams4e-calendar-plan-draft))
        (t
         (let ((teams4e-calendar--event-id (teams4e-calendar-plan--choose-id)))
           (teams4e-calendar-open-event)))))

(defvar teams4e-calendar-plan-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (dolist (binding '(("q" . teams4e-calendar-plan-quit)
                       ("P" . teams4e-calendar-planner) ("i" . teams4e-calendar-invitations)
                       ("X" . teams4e-calendar-clashes) ("g" . teams4e-calendar-plan-refresh)
                       ("j" . teams4e-calendar-plan-next) ("M-j" . teams4e-calendar-plan-next)
                       ("k" . teams4e-calendar-plan-previous) ("M-k" . teams4e-calendar-plan-previous)
                       ("h" . teams4e-calendar-plan-left) ("l" . teams4e-calendar-plan-right)
                       ("t" . teams4e-calendar-plan-today) ("." . teams4e-calendar-plan-date)
                       ("[" . teams4e-calendar-plan-earlier) ("]" . teams4e-calendar-plan-later)
                       ("F" . teams4e-calendar-plan-find-free) ("z" . teams4e-calendar-plan-toggle-hours)
                       ("RET" . teams4e-calendar-plan-activate)
                       ("+" . teams4e-calendar-plan-draft) ("B" . teams4e-calendar-plan-focus)
                       ("e" . teams4e-calendar-edit)
                       ("?" . teams4e-calendar-actions)
                       ("a" . teams4e-calendar-event-actions) ("r" . teams4e-calendar-availability)
                       ("T" . teams4e-calendar-open-chat) ("v" . teams4e-calendar-join)
                       ("C" . teams4e-calendar-capture) ("f" . teams4e-calendar-follow-in-outlook)
                       ("o" . teams4e-calendar-open-outlook) ("O" . teams4e-calendar-open-outlook-web)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map))

(dolist (entry '(("1" . teams4e-calendar-one-day)
                 ("2" . teams4e-calendar-two-days)
                 ("3" . teams4e-calendar-three-days)
                 ("7" . teams4e-calendar-weekline)))
  (when (memq (lookup-key teams4e-calendar-plan-mode-map (kbd (car entry))) '(nil digit-argument))
    (define-key teams4e-calendar-plan-mode-map (kbd (car entry)) (cdr entry))))

(define-derived-mode teams4e-calendar-plan-mode special-mode "Calendar Plan"
  "Plan meetings or review upcoming invitations in the loaded agenda."
  (setq-local bidi-paragraph-direction 'left-to-right
              hl-line-range-function
              (lambda ()
                (when (teams4e-calendar-plan--item)
                  (cons (or (previous-single-property-change (1+ (point)) 'teams4e-calendar-item)
                            (point-min))
                        (or (next-single-property-change (point) 'teams4e-calendar-item)
                            (point-max)))))
              header-line-format
              '(" " (:eval (or (get-text-property (point) 'help-echo)
                               "P Grid    i Invitations    X Conflicts    a Actions    q Agenda"))))
  (buffer-disable-undo)
  (hl-line-mode 1)
  (add-hook 'post-command-hook #'teams4e-calendar-plan--describe-cell nil t)
  (when (fboundp 'evil-local-set-key)
    (dolist (state '(normal motion))
      (dolist (key '("q" "P" "1" "2" "3" "7" "i" "X" "g" "j" "M-j" "k" "M-k" "h" "l" "RET"
                     "[" "]" "t" "." "F" "z" "e" "+" "B" "?" "a" "r" "T" "v" "C" "f" "o" "O"))
        (evil-local-set-key state (kbd key) (lookup-key teams4e-calendar-plan-mode-map (kbd key)))))))

(with-eval-after-load 'evil
  (evil-set-initial-state 'teams4e-calendar-plan-mode 'motion)
  (evil-make-overriding-map teams4e-calendar-plan-mode-map 'motion))

(provide 'teams4e-calendar-plan)
;;; teams4e-calendar-plan.el ends here
