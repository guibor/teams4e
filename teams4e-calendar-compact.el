;;; teams4e-calendar-compact.el --- Independent calendar columns -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Pack each day separately.  A wrapped subject is one invitation, no
;; matter how many lines it occupies.  Rows carry Weekline's usual item
;; keys so every action resolves the live invitation in the owning agenda.

;;; Code:
(require 'teams4e-calendar-weekline)

(defface teams4e-calendar-compact-first
  '((((class color) (background dark)) :foreground "#88d6ff" :weight bold)
    (((class color) (background light)) :foreground "#175c91" :weight bold)
    (t :inherit bold))
  "First date and start times." :group 'teams4e-calendar)

(defface teams4e-calendar-compact-second
  '((((class color) (background dark)) :foreground "#edb7ea" :weight bold)
    (((class color) (background light)) :foreground "#883477" :weight bold)
    (t :inherit bold))
  "Second date and start times." :group 'teams4e-calendar)

(defface teams4e-calendar-compact-third
  '((((class color) (background dark)) :foreground "#93ddd4" :weight bold)
    (((class color) (background light)) :foreground "#006960" :weight bold)
    (t :inherit bold))
  "Third date and start times." :group 'teams4e-calendar)

(defface teams4e-calendar-compact-reply
  '((((class color) (background dark)) :foreground "#ffdb8a" :weight bold)
    (((class color) (background light)) :foreground "#854600" :weight bold)
    (t :inherit warning :weight bold))
  "Invitations waiting for a reply." :group 'teams4e-calendar)

(defun teams4e-calendar-compact--wrap (title width)
  "Break TITLE into lines of at most WIDTH columns without losing words."
  (let ((rest (string-trim title)) lines)
    (while (> (string-width rest) width)
      (let* ((piece (truncate-string-to-width rest width))
             (end (length piece))
             (break (and (not (eq (aref rest end) ?\s))
                         (string-match " +[^ ]*\\'" piece)))
             (cut (if (and break (> break 0)) break end)))
        (push (string-trim-right (substring rest 0 cut)) lines)
        (setq rest (string-trim-left (substring rest cut)))))
    (nreverse (cons rest lines))))

(defun teams4e-calendar-compact--pair (left right width)
  "Fit LEFT and RIGHT against the two edges of WIDTH."
  (concat (teams4e-calendar-weekline--field left (- width (string-width right))) right))

(defun teams4e-calendar-compact--heading (data width ink)
  "Insert the date and actionable totals for DATA."
  (let* ((day (plist-get data :day))
         (events (plist-get data :events))
         (pending (seq-count (lambda (r) (eq (teams4e-calendar--summary-group (nth 2 r)) 'unanswered))
                             events))
         (open (cl-loop for (a b) in (plist-get data :open) sum (- b a)))
         (date (format-time-string (if (< width 32) "%a %d" "%a %d %b") day))
         (totals (concat
                  (when (>= width 48)
                    (propertize (format "%d invite%s   " (length events)
                                        (if (= 1 (length events)) "" "s")) 'face 'shadow))
                  (when (> pending 0)
                    (propertize (format (if (< width 38) "%d?  " "%d to reply   ") pending)
                                'face 'teams4e-calendar-compact-reply))
                  (cond ((not (plist-get data :work)) (propertize "Off day" 'face 'shadow))
                        ((> open 0)
                         (propertize (concat (teams4e-calendar--duration-label open)
                                             (if (< width 32) " free" " open"))
                                     'face 'teams4e-calendar-opening))
                        (t (propertize "No gaps" 'face 'shadow)))))
         (start (point)))
    (insert (teams4e-calendar-compact--pair (propertize date 'face ink) totals width))
    (teams4e-calendar-weekline--mark start day 'date nil nil
                                     (format-time-string "%A, %d %B %Y" day))))

(defun teams4e-calendar-compact--row (data row width ink branch)
  "Insert one event or opening ROW, tagging every visual line identically."
  (pcase-let* ((`(,a ,b ,event) row)
               (day (plist-get data :day))
               (id (teams4e--get event 'id))
               (all (teams4e--get event 'isAllDay))
               (group (and event (teams4e-calendar--summary-group event)))
               (pending (eq group 'unanswered))
               (blocking (and event (nth 2 (teams4e-calendar--availability event))))
               (past (<= b (float-time)))
               (time (if all "All day" (teams4e-calendar-plan--times a b)))
               (title (if event (teams4e-calendar-plan--title event)
                        (concat (teams4e-calendar-weekline--duration row) " free")))
               (info (concat (format-time-string "%a %d   " day) time "   " title
                             (if event (concat "   " (teams4e-calendar--status event))
                               "   + Meeting    B Focus")))
               (after (and blocking (assoc b (plist-get data :open)) b))
               (parent (unless event
                         (cl-loop for (_ end other) in (plist-get data :events)
                                  when (and (= end a) (nth 2 (teams4e-calendar--availability other)))
                                  return (teams4e--get other 'id))))
               (text-width (- width 16))
               (below (and (< text-width 15) (> (string-width title) text-width)))
               (lines (if below (cons "" (teams4e-calendar-compact--wrap title (- width 2)))
                        (teams4e-calendar-compact--wrap title text-width)))
               (face (cond ((not event) '(bold teams4e-calendar-opening))
                           ((or past (not blocking)) 'shadow)
                           (pending 'teams4e-calendar-compact-reply)
                           ((<= a (float-time)) 'bold)))
               (marker (pcase group
                         ('organizing (propertize "+" 'face 'teams4e-calendar-opening))
                         ('unanswered (propertize "?" 'face 'teams4e-calendar-compact-reply))
                         ('tentative (propertize "~" 'face 'teams4e-calendar-tentative))
                         (_ " ")))
               (clock (cond ((not event) (propertize time 'face face))
                            ((or past (not blocking))
                             (teams4e-calendar-weekline--field time 11 'shadow))
                            (all (teams4e-calendar-weekline--field time 11 ink))
                            (t (concat (propertize (substring time 0 5) 'face ink)
                                       (propertize (substring time 5) 'face 'shadow))))))
    (cl-loop for line in lines for i from 0 for start = (point) do
             (let* ((first (zerop i))
                    (edge (if first branch (when (memq branch '(start middle)) 'bar)))
                    (gutter (pcase edge ('start "╭") ('middle "├") ('end "╰") ('bar "│") (_ " ")))
                    (lead (if first (concat " " clock " " marker " ")
                            (make-string (if below 1 15) ?\s))))
               (insert (teams4e-calendar-weekline--field
                        (concat (propertize gutter 'face 'teams4e-calendar-conflict) lead
                                (if face (propertize line 'face face) line))
                        width))
               (teams4e-calendar-weekline--mark start day (or id a) a id info
                                                (unless event (list 'slot day a b)))
               (add-text-properties
                start (point)
                (list 'teams4e-calendar-row-end b 'teams4e-calendar-all-day all
                      'teams4e-calendar-continuation (not first)
                      'teams4e-calendar-pending pending
                      'teams4e-calendar-conflict-start (eq branch 'start)
                      'teams4e-calendar-clashing (and branch t)
                      'teams4e-calendar-gap-after after
                      'teams4e-calendar-inline-gap parent))
               (insert "\n")))))

(defun teams4e-calendar-compact--column (data width ink)
  "Return one day's propertized lines, with brackets around busy clusters."
  (let* ((rows (plist-get data :rows))
         (busy (seq-filter (lambda (r) (and (nth 2 r)
                                            (nth 2 (teams4e-calendar--availability (nth 2 r)))))
                           rows))
         (reach nil))
    (with-temp-buffer
      (dolist (row rows)
        (let (branch)
          ;; A chain A/B/C takes one bracket, but A need not overlap C.
          (when (eq row (car busy))
            (pop busy)
            (let* ((inside (and reach (< (car row) reach)))
                   (end (max (or reach (cadr row)) (cadr row)))
                   (more (and busy (< (caar busy) end))))
              (setq reach end branch (cond ((and inside more) 'middle) (more 'start) (inside 'end)))))
          (teams4e-calendar-compact--row data row width ink branch)))
      (split-string (buffer-string) "\n" t))))

(defun teams4e-calendar-compact--columns (data width)
  "Lay out DATA in independent columns of WIDTH; do not align by time."
  (let* ((inks '(teams4e-calendar-compact-first teams4e-calendar-compact-second
                 teams4e-calendar-compact-third))
         (separator (propertize "  │  " 'face 'shadow))
         (padding (make-string width ?\s))
         (columns (cl-mapcar (lambda (d ink) (teams4e-calendar-compact--column d width ink))
                             data inks)))
    (cl-loop for d in data for ink in inks for i from 0 do
             (when (> i 0) (insert separator))
             (teams4e-calendar-compact--heading d width ink))
    (insert "\n")
    (cl-loop for d in data for i from 0 do
             (when (> i 0) (insert separator))
             (let ((start (point)))
               (teams4e-calendar-weekline--rail d width)
               (teams4e-calendar-weekline--mark start (plist-get d :day) 'date)))
    (insert "\n")
    (while (seq-some #'identity columns)
      (insert (mapconcat (lambda (col) (or (car col) padding)) columns separator) "\n")
      (setq columns (mapcar #'cdr columns)))))

(defvar-local teams4e-calendar-compact--highlighted nil)

(defun teams4e-calendar-compact--highlight ()
  "Underline only the clocks directly overlapping the current meeting."
  (let ((key (and (get-text-property (point) 'teams4e-calendar-clashing)
                  (teams4e-calendar-plan--item))))
    (unless (equal key teams4e-calendar-compact--highlighted)
      (remove-overlays (point-min) (point-max) 'teams4e-calendar-overlap t)
      (setq teams4e-calendar-compact--highlighted key)
      (when key
        (let ((a (get-text-property (point) 'teams4e-calendar-row-start))
              (b (get-text-property (point) 'teams4e-calendar-row-end)))
          (dolist (p (teams4e-calendar-weekline--positions (cadr key)))
            (when (and (get-text-property p 'teams4e-calendar-clashing)
                       (not (equal key (get-text-property p 'teams4e-calendar-item)))
                       (< (get-text-property p 'teams4e-calendar-row-start) b)
                       (> (get-text-property p 'teams4e-calendar-row-end) a))
              (let ((overlay (make-overlay (+ p 2) (+ p 13))))
                (overlay-put overlay 'teams4e-calendar-overlap t)
                (overlay-put overlay 'evaporate t)
                (overlay-put overlay 'face '(:underline t))))))))))

(defun teams4e-calendar-compact--draw (data width)
  "Render DATA from a complete agenda within WIDTH text columns."
  (let* ((days (seq-filter (lambda (d) (plist-get d :events)) data))
         (columns (or days data))
         (n (length columns))
         (w (/ (- width (* 5 (1- n))) n))
         (name (buffer-local-value 'teams4e-calendar--name teams4e-calendar--owner))
         (legend (concat (propertize "╭ " 'face 'teams4e-calendar-conflict)
                         (propertize "Overlap   + Host   ~ Tentative   " 'face 'shadow)
                         (propertize "? Reply" 'face 'teams4e-calendar-compact-reply))))
    (setq teams4e-calendar-compact--highlighted nil)
    (add-hook 'post-command-hook #'teams4e-calendar-compact--highlight nil t)
    (insert (teams4e-calendar-compact--pair
             (propertize (concat "Unfiltered   " (teams4e-calendar--line name)
                                 (when (>= width 100)
                                   (substitute-command-keys "     \\[teams4e-calendar-actions] Actions")))
                         'face 'shadow)
             (if (>= width 68) legend "") width) "\n")
    ;; Leave the space to busy dates, but keep quiet dates and their
    ;; bookable intervals reachable by keyboard, mouse and slot actions.
    (when days
      (dolist (d data)
        (unless (plist-get d :events)
          (let* ((day (plist-get d :day)) (gap (car (plist-get d :open)))
                 (label (concat (format-time-string "%a %d %b" day)
                                (if (plist-get d :work) "   No meetings" "   Off day")))
                 (beg (point)))
            (insert (propertize (truncate-string-to-width label width) 'face 'shadow))
            (teams4e-calendar-weekline--mark beg day 'date)
            (if gap
                (progn
                  (if (< (- width (current-column)) 29) (insert "\n") (insert "   "))
                  (teams4e-calendar-compact--row d gap (- width (current-column))
                                                 'teams4e-calendar-compact-first nil))
              (insert "\n"))))))
    (if (>= w 24)
        (teams4e-calendar-compact--columns columns w)
      (dolist (d columns) (teams4e-calendar-compact--columns (list d) width)))))

(provide 'teams4e-calendar-compact)
;;; teams4e-calendar-compact.el ends here
