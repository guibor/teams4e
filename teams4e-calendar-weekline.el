;;; teams4e-calendar-weekline.el --- Compact calendar comparisons -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Independent agendas or a shared start-time axis for one to three days,
;; or a week of strips and a day agenda.  The agenda owns the only event list.
;; Rows are (START END EVENT [MOVE GAP-AFTER]); a standalone gap has no EVENT.

;;; Code:
(require 'teams4e-calendar-plan)
(require 'svg)

(autoload 'teams4e-calendar-compact--draw "teams4e-calendar-compact")

(declare-function evil-local-set-key "evil-core" (state key def))
(declare-function evil-make-overriding-map "evil-core" (keymap &optional state copy))
(declare-function evil-set-initial-state "evil-core" (mode state))

(defcustom teams4e-calendar-weekline-minutes 90
  "Initial uninterrupted duration, in minutes, for a Weekline search."
  :type 'natnum :group 'teams4e-calendar)

(defcustom teams4e-calendar-weekline-layout 'compact
  "How to display one, two or three days.
Compact wraps subjects in independent agendas.  Aligned puts simultaneous
starts on one row.  Use = to switch locally without changing this default."
  :type '(choice (const compact) (const aligned)) :group 'teams4e-calendar)

(defcustom teams4e-calendar-weekline-graphics t
  "Use proportional time strips on graphical frames with SVG support.
Otherwise draw the same information using fixed-width characters."
  :type 'boolean :group 'teams4e-calendar)

(defface teams4e-calendar-weekline-away
  '((((class color) (background dark)) :foreground "#bbaacf")
    (((class color) (background light)) :foreground "#695277")
    (t :inherit shadow))
  "Out-of-office intervals in a time strip." :group 'teams4e-calendar)

(defvar-local teams4e-calendar-weekline--span 7)
(defvar-local teams4e-calendar-weekline--clock nil)
(defvar-local teams4e-calendar-weekline--first nil)
(defvar-local teams4e-calendar-weekline--minutes nil)
(defvar-local teams4e-calendar-weekline--preview nil)
(defvar-local teams4e-calendar-weekline--width nil)
(defvar-local teams4e-calendar-weekline--gap-return nil
  "Opening and origin positions for a round trip within one rendering.")

(defun teams4e-calendar-weekline--day-view-p ()
  "Whether we are comparing days rather than searching or previewing."
  (and (< teams4e-calendar-weekline--span 7)
       (not teams4e-calendar-weekline--minutes)
       (not teams4e-calendar-weekline--preview)))

(defun teams4e-calendar-weekline--compact-p ()
  "Whether this view uses independent day columns."
  (and (eq teams4e-calendar-weekline-layout 'compact)
       (teams4e-calendar-weekline--day-view-p)))

(defun teams4e-calendar-weekline--gaps (day)
  "Return genuine remaining working intervals on DAY, including small gaps."
  (let ((teams4e-calendar-free-gap-minutes 1)
        (now (teams4e-calendar--usable-slot-start 0)))
    (cl-loop for (a b) in (teams4e-calendar--free-gaps day)
             for start = (max now a)
             when (< start b) collect (list start b))))

(defun teams4e-calendar-weekline--length (row) (- (cadr row) (car row)))
(defun teams4e-calendar-weekline--duration (row)
  (teams4e-calendar--duration-label (teams4e-calendar-weekline--length row)))

(defun teams4e-calendar-weekline--longest (rows)
  (let (best)
    (dolist (row rows best)
      (when (or (not best) (> (teams4e-calendar-weekline--length row) (teams4e-calendar-weekline--length best)))
        (setq best row)))))

(defun teams4e-calendar-weekline--moves (day event gaps &optional minutes)
  "Preview moving EVENT into GAPS on DAY, without modifying any event.
Keep the nearest and longest improvements, optionally requiring MINUTES.
Only a newly available interval touching the original meeting can qualify."
  (when (and gaps (teams4e-calendar--editable-p event)
             (nth 2 (teams4e-calendar--availability event))
             (not (equal (teams4e--get event 'showAs) "oof")))
    (let* ((a (float-time (teams4e-calendar--time event 'start)))
           (b (float-time (teams4e-calendar--time event 'end)))
           (duration (- b a))
           (threshold (* 60 (or minutes 0)))
           (before (teams4e-calendar-weekline--length (teams4e-calendar-weekline--longest gaps)))
           nearest longest)
      (when (and (> duration 0) (>= a (teams4e-calendar--usable-slot-start (float-time day)))
                 (<= b (float-time (teams4e-calendar--midnight day 1))))
        ;; Removing this occurrence is local to this calculation.  Try both
        ;; ends of real gaps so moving it never crowds another appointment.
        (let* ((teams4e-calendar--events (remq event teams4e-calendar--events))
               (open (seq-find (lambda (g) (and (<= (car g) a) (>= (cadr g) b)))
                               (teams4e-calendar-weekline--gaps day))))
          (when open
            (pcase-dolist (`(,x ,y) gaps)
              (when (>= (- y x) duration)
                (dolist (start (delete-dups (list x (- y duration))))
                  (let* ((end (+ start duration))
                         (from (if (<= end a) (max (car open) end) (car open)))
                         (to (if (>= start b) (min (cadr open) start) (cadr open)))
                         (gain (- to from))
                         (distance (abs (- start a)))
                         (move (list :start start :end end :gap (list from to)
                                     :distance distance :version (teams4e--get event 'changeKey))))
                    (when (and (>= gain threshold) (> gain before))
                      (when (or (not nearest) (< distance (plist-get nearest :distance)))
                        (setq nearest move))
                      (when (or (not longest)
                                (> gain (teams4e-calendar-weekline--length (plist-get longest :gap)))
                                (and (= gain (teams4e-calendar-weekline--length (plist-get longest :gap)))
                                     (< distance (plist-get longest :distance))))
                        (setq longest move))))))))))
      (when nearest (delete-dups (list nearest longest))))))

(defun teams4e-calendar-weekline--timeline (events gaps inline)
  "Attach GAPS to the preceding busy event when INLINE.
Only modify transient row tuples, never the calendar's event alists."
  (let ((rows (copy-sequence events)))
    (dolist (gap gaps rows)
      (let ((prior (and inline
                        (seq-find (lambda (row)
                                    (and (= (cadr row) (car gap))
                                         (nth 2 (teams4e-calendar--availability (nth 2 row)))))
                                  events))))
        (if prior (nconc prior (list nil gap)) (push gap rows))))))

(defun teams4e-calendar-weekline--data (day minutes &optional inline)
  "Derive a transient DAY from the unfiltered agenda, optionally for MINUTES."
  (let* ((teams4e-calendar--filter "") (teams4e-calendar--show-declined nil)
         (end (float-time (teams4e-calendar--midnight day 1)))
         (gaps (teams4e-calendar-weekline--gaps day))
         (minimum (or minutes teams4e-calendar-free-gap-minutes))
         (open (and minimum (seq-filter (lambda (gap) (>= (teams4e-calendar-weekline--length gap) (* 60 minimum))) gaps)))
         (events (cl-loop for event in (teams4e-calendar--day-events day)
                          for a = (max (float-time day) (float-time (teams4e-calendar--time event 'start)))
                          for b = (min end (float-time (teams4e-calendar--time event 'end)))
                          when (< a b) collect (list a b event)))
         (rows (cond ((not minutes) (teams4e-calendar-weekline--timeline events open inline))
                     (open open)
                     (t (cl-loop for row in events
                                 for moves = (teams4e-calendar-weekline--moves day (nth 2 row) gaps minutes)
                                 when moves collect (append row (list (car moves))))))))
    (list :day day :events events :gaps gaps :open open
          :clashes (teams4e-calendar--conflicts day)
          :work (memq (nth 6 (decode-time day)) teams4e-calendar-work-days)
          :rows (cl-stable-sort rows #'< :key #'car))))

(defun teams4e-calendar-weekline--window ()
  (or (get-buffer-window (current-buffer) t) (selected-window)))

(defun teams4e-calendar-weekline--field (text width &optional face)
  "Fit TEXT into exactly WIDTH display columns, preserving its properties."
  (let ((s (truncate-string-to-width text (max 1 width) 0 ?\s (if (< width 4) "." ".."))))
    (if face (propertize s 'face face) s)))

(defun teams4e-calendar-weekline--track (data &optional move)
  "Return styled segments inside working hours in paint order."
  (let ((minimum (* 60 (or teams4e-calendar-weekline--minutes teams4e-calendar-weekline-minutes))))
    (append
     (if teams4e-calendar-weekline--preview
         (let ((gap (or (plist-get move :gap) (teams4e-calendar-weekline--longest (plist-get data :gaps)))))
           (list (list (car gap) (cadr gap) 'teams4e-calendar-opening 7 ?-)))
       (cl-loop for gap in (plist-get data :gaps)
                when (or (not teams4e-calendar-weekline--minutes) (>= (teams4e-calendar-weekline--length gap) minimum))
                collect (list (car gap) (cadr gap) 'teams4e-calendar-opening
                              (if (>= (teams4e-calendar-weekline--length gap) minimum) 6 2) ?-)))
     (cl-loop for (a b event) in (plist-get data :events)
              for (_ face blocks) = (teams4e-calendar--availability event)
              when (and blocks (not (and move (equal (teams4e--get event 'id) teams4e-calendar-weekline--preview))))
              collect (list a b (cond ((and teams4e-calendar-weekline--preview (equal teams4e-calendar-weekline--preview (teams4e--get event 'id)))
                                       'warning)
                                      ((or (<= b (float-time)) teams4e-calendar-weekline--minutes teams4e-calendar-weekline--preview) 'shadow)
                                      ((eq face 'teams4e-calendar-out-of-office)
                                       'teams4e-calendar-weekline-away)
                                      (t face))
                            12 (if (equal 'teams4e-calendar-tentative face) ?? ?=)))
     (when move (list (list (plist-get move :start) (plist-get move :end) 'warning 13 ?+)))
     (cl-loop for (a b) in (plist-get data :clashes)
              collect (list a b 'teams4e-calendar-conflict 16 ?!)))))

(defun teams4e-calendar-weekline--hours ()
  (if teams4e-calendar-plan--all-hours '(0 . 24)
    (buffer-local-value 'teams4e-calendar-work-hours teams4e-calendar--owner)))

(defun teams4e-calendar-weekline--rail (data width &optional move)
  "Draw an exact working-hours strip, with a text fallback in terminals."
  (let* ((day (plist-get data :day))
         (hours (teams4e-calendar-weekline--hours))
         (clock (lambda (hour)
                  (let ((p (decode-time day)))
                    (float-time (encode-time 0 0 hour (nth 3 p) (nth 4 p) (nth 5 p))))))
         (a (funcall clock (car hours))) (b (funcall clock (cdr hours)))
         (frame (window-frame (teams4e-calendar-weekline--window)))
         (graphic (and teams4e-calendar-weekline-graphics (display-graphic-p frame) (image-type-available-p 'svg)))
         (w (if graphic (* width (frame-char-width frame)) width))
         (image (and graphic (svg-create w 18)))
         (line (make-string width ?.))
         (now (float-time)))
    (cl-labels ((x (ts) (round (* w (/ (- ts a) (max 1.0 (- b a))))))
                (color (face) (face-foreground face frame t)))
      (if image
          (progn
            (svg-rectangle image 0 9 w 1 :fill (color 'shadow) :opacity 0.45)
            (cl-loop for hour from (car hours) below (cdr hours) do
                     (svg-rectangle image (x (funcall clock hour)) 3 1 12
                                    :fill (color 'shadow) :opacity 0.45)))
        (put-text-property 0 width 'face 'shadow line))
      (pcase-dolist (`(,from ,to ,face ,height ,char) (teams4e-calendar-weekline--track data move))
        (when (and (< from b) (> to a))
          (let* ((start (max 0 (min (1- w) (x from))))
                 (end (min w (max (1+ start) (x to)))))
            (if image
                (svg-rectangle image start (/ (- 18 height) 2) (max 1 (- end start 1)) height
                               :rx 2 :fill (color face) :opacity (if (eq face 'shadow) 0.55 1))
              (cl-loop for pos from start below end do (aset line pos char))
              (put-text-property start end 'face face line)))))
      (when (and (<= a now) (< now b))
        (let ((pos (min (1- w) (x now))))
          (if image (svg-rectangle image pos 0 2 18 :fill (color 'default))
            (aset line pos ?|) (put-text-property pos (1+ pos) 'face 'bold line))))
      (if image (insert-image (svg-image image :scale 1 :ascent 'center)) (insert line)))))

(defun teams4e-calendar-weekline--summary (data width)
  (let* ((gaps (plist-get data :gaps))
         (best (teams4e-calendar-weekline--longest gaps))
         (count (length (plist-get data :open)))
         (clash (plist-get data :clashes))
         (reply (seq-some (lambda (row)
                            (eq (teams4e-calendar--summary-group (nth 2 row)) 'unanswered))
                          (plist-get data :events)))
         (hint (cond (clash (if (< width 26) " !" "  Clash"))
                     (reply (if (< width 26) " ?" "  Reply")) (t "")))
         (label
          (cond ((not (plist-get data :work)) "Off day")
                ((and teams4e-calendar-weekline--minutes (> count 0)) (format "%d fit%s" count (if (= count 1) "" "s")))
                ((and teams4e-calendar-weekline--minutes (plist-get data :rows)) "If moved")
                (teams4e-calendar-weekline--minutes "No fit")
                ((not best) "No gap")
                ((>= (- width (length hint)) 18)
                 (concat (teams4e-calendar-plan--times (car best) (cadr best)) " " (teams4e-calendar-weekline--duration best)))
                (t (teams4e-calendar-weekline--duration best)))))
    (insert (teams4e-calendar-weekline--field label (- width (length hint))
                                              (cond ((and teams4e-calendar-weekline--minutes (zerop count)) 'shadow)
                                                    (best 'teams4e-calendar-opening) (t 'shadow)))
            (propertize hint 'face (if clash 'teams4e-calendar-conflict 'warning)))))

(defun teams4e-calendar-weekline--stamp (row)
  (if (teams4e--get (nth 2 row) 'isAllDay) "All" (format-time-string "%H:%M" (car row))))

(defun teams4e-calendar-weekline--mark (beg day key &optional time id info slot move)
  (add-text-properties
   beg (point)
   (list 'teams4e-calendar-item (list 'line day key)
         'teams4e-calendar-day-time day 'teams4e-calendar-row-start time
         'teams4e-calendar-event id 'teams4e-calendar-plan-slot slot
         'teams4e-calendar-plan-minutes (and slot teams4e-calendar-weekline--minutes)
         'teams4e-calendar-move move 'mouse-face 'highlight 'help-echo info)))

(defun teams4e-calendar-weekline--cell (data row width &optional detail)
  "Insert a single actionable ROW of DATA.  DETAIL includes its interval."
  (pcase-let* ((`(,a ,b ,event ,move ,after) row)
               (day (plist-get data :day))
               (id (teams4e--get event 'id))
               (status (and event (teams4e-calendar--availability event)))
               (title (if event (teams4e-calendar-plan--title event) "Free"))
               (duration (teams4e-calendar-weekline--duration row))
               (clash (and event (seq-some (lambda (x) (memq event (nth 2 x)))
                                           (plist-get data :clashes))))
               (reply (and event (eq (teams4e-calendar--summary-group event) 'unanswered)))
               (active (and event (<= a (float-time)) (< (float-time) b)))
               (face (cond (move 'warning) ((not event) 'teams4e-calendar-opening)
                           ((or (<= b (float-time)) (not (nth 2 status))) 'shadow)
                           (clash 'teams4e-calendar-conflict)
                           (active 'bold) (reply 'warning) (t (cadr status))))
               (prefix (cond (move "Move ") ((and clash reply) "!? ") (clash "! ") (reply "? ") (active "> ") (t "")))
               (time (if (teams4e--get event 'isAllDay) "All day" (teams4e-calendar-plan--times a b)))
               (end (if (equal time "All day") "" (substring time -5)))
               (column (not (or detail teams4e-calendar-weekline--minutes)))
               (space (cond ((and detail after) 19) ((and column event) 7) (t 0)))
               (info (concat (format-time-string "%a %d  " day) time "  " title
                             (when event (concat "   " (teams4e-calendar--status event)))
                             (when clash "   Overlap")
                             (when move "   Preview only")))
               (suffix (cond (move (concat " ->" (teams4e-calendar-weekline--duration (plist-get move :gap))))
                             (detail "")
                             ((not event) (concat " until " (format-time-string "%H:%M" b)))
                             ((>= width 29) (concat "  " end))
                             (t "")))
               (pos (point)))
    (when (and detail (>= width 23))
      (insert (teams4e-calendar-weekline--field time 13 (if event 'shadow face)))
      (cl-decf width 13))
    (insert (teams4e-calendar-weekline--field (concat prefix title
                                                      (when (and (not event) (or detail (> width 20)))
                                                        (concat " " duration)))
                                              (- width space (length suffix)) face)
            (propertize suffix 'face (cond (move 'warning) ((not event) 'teams4e-calendar-opening)
                                           (t 'shadow))))
    (put-text-property pos (point) 'teams4e-calendar-row-end b)
    (when (teams4e--get event 'isAllDay)
      (put-text-property pos (point) 'teams4e-calendar-all-day t))
    (teams4e-calendar-weekline--mark pos day (or id a) a id info (unless event (list 'slot day a b)) move)
    (when after (put-text-property pos (point) 'teams4e-calendar-gap-after b))
    (cond (after
           (let ((beg (point)))
             (insert (propertize (if detail
                                     (format "  %-5s until %s" (teams4e-calendar-weekline--duration after)
                                             (format-time-string "%H:%M" (cadr after)))
                                   (format "%7s" (teams4e-calendar-weekline--duration after)))
                                 'face 'teams4e-calendar-opening))
             (put-text-property beg (point) 'teams4e-calendar-inline-gap id)
             (put-text-property beg (point) 'teams4e-calendar-row-end (cadr after))
             (teams4e-calendar-weekline--mark beg day b b nil
                                              (concat "Free   " (teams4e-calendar-plan--times b (cadr after)) "   + Meeting    B Focus")
                                              (list 'slot day b (cadr after)))))
          ((> space 0) (insert (make-string space ?\s))))))

(defun teams4e-calendar-weekline--label (day current width)
  (let ((today (equal day (teams4e-calendar--midnight (current-time)))))
    (teams4e-calendar-weekline--field
     (concat (format-time-string (if (< width 11) "%a %d" "%a %d %b") day)
             (when (and today (>= width 17)) "  Today"))
     width (cond (current '(:inherit teams4e-calendar-busy :weight bold :underline t))
                 (today 'teams4e-calendar-busy) (t 'bold)))))

(defun teams4e-calendar-weekline--columns (data selected)
  "Align exact local starts, not a fixed number of slots per hour.
Simultaneous starts get separate rows with separate invitation identities."
  (let* ((width (- (/ (- teams4e-calendar-weekline--width 6) (length data)) 2))
         (axis (sort (delete-dups (cl-loop for d in data append
                                           (mapcar #'teams4e-calendar-weekline--stamp (plist-get d :rows))))
                     (lambda (a b) (or (equal a "All") (and (not (equal b "All")) (string< a b)))))))
    (dolist (kind '(date rail best))
      (insert (propertize (pcase kind ('date "      ") ('rail "      ")
                                 (_ (if teams4e-calendar-weekline--minutes "Fits  " "Best  "))) 'face 'shadow))
      (dolist (d data)
        (let ((day (plist-get d :day)) (pos (point)))
          (pcase kind
            ('date
             (let ((labels (cond (teams4e-calendar-weekline--minutes "") ((>= width 29) "  Until   Free") (t "   Free"))))
               (insert (teams4e-calendar-weekline--label day (equal day selected) (- width (length labels)))
                       (propertize labels 'face 'shadow))))
            ('rail (teams4e-calendar-weekline--rail d width))
            ('best (teams4e-calendar-weekline--summary d width)))
          (teams4e-calendar-weekline--mark pos day kind))
        (insert "  "))
      (insert "\n"))
    (insert "\n")
    (dolist (stamp axis)
      (let ((columns
             (mapcar (lambda (d)
                       (seq-filter (lambda (row) (equal stamp (teams4e-calendar-weekline--stamp row))) (plist-get d :rows)))
                     data)))
        (dotimes (n (apply #'max (mapcar #'length columns)))
          (insert (teams4e-calendar-weekline--field (if (= n 0) stamp "") 6 'shadow))
          (cl-mapc
           (lambda (d rows)
             (if-let ((row (nth n rows)))
                 (teams4e-calendar-weekline--cell d row width)
               (let* ((inside (and (= n 0) (not (equal stamp "All"))
                                   (not teams4e-calendar-weekline--minutes)
                                   (seq-some
                                    (lambda (r)
                                      (and (nth 2 (teams4e-calendar--availability (nth 2 r)))
                                           (not (teams4e--get (nth 2 r) 'isAllDay))
                                           (string< (teams4e-calendar-weekline--stamp r) stamp)
                                           (string< stamp (format-time-string "%H:%M" (cadr r)))))
                                    (plist-get d :events)))))
                 (insert (teams4e-calendar-weekline--field (if inside "|" "") width 'shadow))))
             (insert "  "))
           data columns)
          (insert "\n"))))
    (unless axis
      (insert (propertize (if teams4e-calendar-weekline--minutes "No matching openings.\n" "No events or working hours.\n")
                          'face 'shadow)))))

(defun teams4e-calendar-weekline--strip (data selected)
  "One line per local day, plus the selected day's actionable detail."
  (let* ((width teams4e-calendar-weekline--width)
         (label (if (>= width 69) 13 9))
         (summary (cond ((>= width 69) 26) ((>= width 42) 13) (t 10)))
         (rail (- width label summary 2))
         (hours (teams4e-calendar-weekline--hours))
         (active (seq-find (lambda (d) (equal (plist-get d :day) selected)) data)))
    (insert (make-string label ?\s))
    (dotimes (i (- (cdr hours) (car hours)))
      (let* ((count (- (cdr hours) (car hours)))
             (size (- (/ (* rail (1+ i)) count) (/ (* rail i) count))))
        (when (> size 0)
          (insert (teams4e-calendar-weekline--field (if (>= size 3) (format "%02d" (+ i (car hours))) "") size 'shadow)))))
    (insert "  " (teams4e-calendar-weekline--field (if teams4e-calendar-weekline--minutes "Fits" "Longest") summary 'shadow) "\n")
    (dolist (d data)
      (let* ((day (plist-get d :day)) (pos (point)) (current (equal day selected)))
        (insert (if current "> " "  ") (teams4e-calendar-weekline--label day current (- label 2)))
        (teams4e-calendar-weekline--rail d rail)
        (insert "  ")
        (teams4e-calendar-weekline--summary d summary)
        (teams4e-calendar-weekline--mark pos day 'date)
        (insert "\n")))
    (insert "\n")
    (let* ((gaps (plist-get active :gaps))
           (total (apply #'+ (mapcar #'teams4e-calendar-weekline--length gaps)))
           (rows (plist-get active :rows))
           (inline (and (not teams4e-calendar-weekline--minutes) (>= width 54))))
      (insert (teams4e-calendar-weekline--field
               (concat (format-time-string "%A %d %b" selected)
                       (when gaps (concat "   " (teams4e-calendar--duration-label total) " free")))
               (if inline (- width 19) width) 'bold)
              (if inline (propertize "  Then free" 'face 'shadow) "") "\n")
      (unless rows
        (insert (propertize (if teams4e-calendar-weekline--minutes "No matching opening.\n" "No events or openings.\n")
                            'face 'shadow)))
      (dolist (row rows)
        (teams4e-calendar-weekline--cell active row width t)
        (insert "\n")))))

(defun teams4e-calendar-weekline--comparison (data)
  "Show a local what-if for the selected occurrence.  Return nil if stale."
  (let* ((day (plist-get data :day))
         (row (seq-find (lambda (r) (equal teams4e-calendar-weekline--preview (teams4e--get (nth 2 r) 'id)))
                        (plist-get data :events)))
         (event (nth 2 row))
         (minutes teams4e-calendar-weekline--minutes)
         (moves (and event (with-current-buffer teams4e-calendar--owner
                             (teams4e-calendar-weekline--moves day event (plist-get data :gaps) minutes)))))
    (when moves
      (insert (propertize (concat (format-time-string "%a %d   " day) (teams4e-calendar-plan--title event)) 'face 'bold)
              "\n" (propertize (if (< teams4e-calendar-weekline--width 48) "Preview. Guests not checked."
                                 "Preview only. Attendee availability not checked.") 'face 'warning)
              "\n\n")
      (let ((wide (>= teams4e-calendar-weekline--width 58))
            (rail (and (>= teams4e-calendar-weekline--width 72) (- teams4e-calendar-weekline--width 51)))
            (best (teams4e-calendar-weekline--longest (plist-get data :gaps))))
        (insert (propertize (if wide "           Meeting         Uninterrupted time\n"
                              "        Meeting      Opening\n") 'face 'shadow))
        (insert (teams4e-calendar-weekline--field "Current" (if wide 11 8) 'shadow)
                (teams4e-calendar-weekline--field (teams4e-calendar-plan--times (car row) (cadr row)) (if wide 16 13) 'shadow)
                (teams4e-calendar-weekline--field (concat (teams4e-calendar-plan--times (car best) (cadr best)) "  " (teams4e-calendar-weekline--duration best))
                                                  (if wide 24 18) 'shadow))
        (when rail (teams4e-calendar-weekline--rail data rail))
        (insert "\n")
        (cl-loop for move in moves for label in '("Nearest" "Longest")
                 for gap = (plist-get move :gap)
                 for a = (plist-get move :start) for b = (plist-get move :end)
                 for pos = (point) do
                 (insert (teams4e-calendar-weekline--field label (if wide 11 8) 'bold)
                         (teams4e-calendar-weekline--field (teams4e-calendar-plan--times a b) (if wide 16 13) 'teams4e-calendar-busy)
                         (teams4e-calendar-weekline--field (concat (teams4e-calendar-plan--times (car gap) (cadr gap)) "  " (teams4e-calendar-weekline--duration gap))
                                                           (if wide 24 18) 'teams4e-calendar-opening))
                 (when rail (teams4e-calendar-weekline--rail data rail move))
                 (teams4e-calendar-weekline--mark pos day (list teams4e-calendar-weekline--preview a) a teams4e-calendar-weekline--preview
                                                  "RET Review edit    r Check availability    TAB Back" nil move)
                 (insert "\n")))
      t)))

(defun teams4e-calendar-weekline--positions (day &optional vertical)
  "Return only actionable positions for DAY, never column filler."
  (let ((p (point-min)) rows)
    (while (< p (point-max))
      (when (and (equal day (get-text-property p 'teams4e-calendar-day-time))
                 (not (get-text-property p 'teams4e-calendar-continuation))
                 (or (not vertical) (not (get-text-property p 'teams4e-calendar-inline-gap)))
                 (get-text-property p 'teams4e-calendar-row-start))
        (push p rows))
      (setq p (next-single-property-change p 'teams4e-calendar-item nil (point-max))))
    (nreverse rows)))

(defun teams4e-calendar-weekline--locate (day key at)
  "Restore an exact KEY or choose the nearest item to AT on DAY."
  (or (and (nth 2 key) (teams4e-calendar--find-item (seq-take key 3)))
      (and teams4e-calendar-weekline--preview (car (teams4e-calendar-weekline--positions day)))
      (let ((distance most-positive-fixnum) best)
        (dolist (p (teams4e-calendar-weekline--positions day) best)
          (let* ((start (get-text-property p 'teams4e-calendar-row-start))
                 (end (get-text-property p 'teams4e-calendar-row-end))
                 (score (cond ((and at (get-text-property p 'teams4e-calendar-all-day)) 90000)
                              ((and at end (<= start at) (< at end)) 0)
                              (at (abs (- start at))) (t start))))
            (when (< score distance) (setq best p distance score)))))
      (teams4e-calendar--find-item (list 'line day 'date))
      (point-min)))

(defun teams4e-calendar-weekline--page (days day)
  "Keep DAY visible in a sliding window inside the loaded DAYS."
  (let* ((span (min (length days) teams4e-calendar-weekline--span))
         (index (or (seq-position days day #'equal) 0))
         (old (or (seq-position days teams4e-calendar-weekline--first #'equal) index))
         (offset (min (- (length days) span) index (max old (- (1+ index) span)))))
    (seq-take (nthcdr offset days) span)))

(defun teams4e-calendar-weekline--render (&optional target)
  "Reproject the existing calendar.  TARGET is (line DAY ID [TIME])."
  (let* ((inhibit-read-only t)
         (teams4e-calendar--parsed-times (make-hash-table :test #'eq))
         (owner (teams4e-calendar-plan--owner))
         (days (with-current-buffer owner (teams4e-calendar-plan--days)))
         (complete (with-current-buffer owner (teams4e-calendar-ui--complete-p)))
         (key (or target (teams4e-calendar-plan--item) teams4e-calendar-plan--resume))
         (day (if (member (nth 1 key) days) (nth 1 key) (car days)))
         (at (or (nth 3 key) (unless target (get-text-property (point) 'teams4e-calendar-row-start))
                 (when (equal day (teams4e-calendar--midnight (current-time))) (float-time))))
         (page (teams4e-calendar-weekline--page days day))
         (minutes teams4e-calendar-weekline--minutes)
         ;; Build the normal projection even for TAB: a preview can fail
         ;; or disappear on refresh.  Its fallback still needs real gap rows.
         (compact (let ((teams4e-calendar-weekline--preview nil))
                    (teams4e-calendar-weekline--compact-p)))
         (width (max 26 (1- (window-body-width (teams4e-calendar-weekline--window)))))
         (columns (and (< teams4e-calendar-weekline--span 7) (>= width (+ 6 (* 23 (length page)))))))
    (setq teams4e-calendar-plan--range (with-current-buffer owner (teams4e-calendar--key))
          teams4e-calendar-plan--resume (and (not complete) key)
          teams4e-calendar-weekline--gap-return nil
          teams4e-calendar-weekline--first (car page) teams4e-calendar-weekline--width width)
    (erase-buffer)
    (unless (and complete compact)
      (insert (teams4e-calendar-weekline--field
               (concat (pcase teams4e-calendar-weekline--span
                         (7 "Weekline") (1 "1 day") (n (format "%d days" n)))
                       (when minutes (format "   %dm+" minutes))
                       (format-time-string "   %d %b" (car page))
                       (format-time-string " - %d %b" (car (last page)))
                       (if (> width 68) (concat "   " (buffer-local-value 'teams4e-calendar--name owner)
                                                "   Unfiltered") ""))
               width 'bold) "\n\n"))
    (if (not complete)
        (insert (propertize (if (buffer-local-value 'teams4e-calendar--loading owner)
                                "Loading calendar..." "Incomplete calendar. Refresh with g.")
                            'face 'warning))
      (let* ((inline (and (not compact) (or columns (>= width 54))))
             (data (with-current-buffer owner
                     (mapcar (lambda (d) (teams4e-calendar-weekline--data d minutes inline)) page)))
             (selected (nth (seq-position page day #'equal) data)))
        (unless (and teams4e-calendar-weekline--preview (teams4e-calendar-weekline--comparison selected))
          (setq teams4e-calendar-weekline--preview nil)
          (cond (compact (teams4e-calendar-compact--draw data width))
                (columns (teams4e-calendar-weekline--columns data day))
                (t (teams4e-calendar-weekline--strip data day))))))
    (setq mode-name (cond (teams4e-calendar-weekline--preview "Move preview")
                          (minutes "Openings")
                          (compact (format "Compact %dd" teams4e-calendar-weekline--span))
                          (t "Weekline")))
    (goto-char (if complete (teams4e-calendar-weekline--locate day key at) (point-min)))
    (set-buffer-modified-p nil)))

(defun teams4e-calendar-weekline--resize (window)
  (when (and (eq (current-buffer) (window-buffer window))
             (eq window (teams4e-calendar-weekline--window)) (buffer-live-p teams4e-calendar--owner)
             teams4e-calendar-weekline--width (/= teams4e-calendar-weekline--width (max 26 (1- (window-body-width window)))))
    (teams4e-calendar-weekline--render)))

(defun teams4e-calendar-weekline--shift (direction)
  "Page by the displayed span.  Reuse a complete in-range page locally."
  (let* ((owner (teams4e-calendar-plan--owner))
         (span teams4e-calendar-weekline--span)
         (start (teams4e-calendar--midnight teams4e-calendar-weekline--first (* direction span)))
         (end (teams4e-calendar--midnight start span))
         (range (with-current-buffer owner (teams4e-calendar--range))))
    (setq teams4e-calendar-weekline--preview nil teams4e-calendar-weekline--clock nil)
    (when (or (time-less-p start (car range)) (time-less-p (cadr range) end))
      (with-current-buffer owner
        (setq teams4e-calendar--date start teams4e-calendar--focus start teams4e-calendar--focus-day-heading t)
        ;; Leave room in the direction of travel when loading a rolling week.
        (when (eq teams4e-calendar--view 'week)
          (setq teams4e-calendar--week-anchor
                (if (> direction 0) start (teams4e-calendar--midnight end -7))))
        (teams4e-calendar--show-range)))
    (setq teams4e-calendar-weekline--first start)
    (teams4e-calendar-weekline--render (list 'line start nil))))

(defun teams4e-calendar-weekline--move (step by-day)
  "Move STEP real items or, with BY-DAY, local dates without reloading."
  (let* ((day (or (get-text-property (point) 'teams4e-calendar-day-time) teams4e-calendar-weekline--first))
         (time (get-text-property (point) 'teams4e-calendar-row-start)))
    (when day
      (if by-day
          (let* ((next (teams4e-calendar--midnight day step))
                 (item (teams4e-calendar-plan--item))
                 (travel (and (equal (car-safe teams4e-calendar-weekline--clock) item)
                              teams4e-calendar-weekline--clock))
                 (parts (or (nth 1 travel) (decode-time (or time day))))
                 (origin (or (nth 2 travel) item))
                 (key (and (equal next (cadr origin)) origin))
                 (date (decode-time next))
                 (at (encode-time 0 (nth 1 parts) (nth 2 parts) (nth 3 date)
                                  (nth 4 date) (nth 5 date))))
            (if (with-current-buffer (teams4e-calendar-plan--owner) (member next (teams4e-calendar-plan--days)))
                (progn
                  (setq teams4e-calendar-weekline--preview nil)
                  (if (and (teams4e-calendar-weekline--compact-p)
                           (teams4e-calendar--find-item (list 'line next 'date)))
                      (goto-char (teams4e-calendar-weekline--locate next key (float-time at)))
                    (teams4e-calendar-weekline--render (list 'line next (nth 2 key) (float-time at))))
                  (setq teams4e-calendar-weekline--clock
                        (list (teams4e-calendar-plan--item) parts origin)))
              (message "End of loaded range. Use H or L to change range.")))
        (setq teams4e-calendar-weekline--clock nil)
        (let* ((rows (teams4e-calendar-weekline--positions day t))
               (parent (unless (teams4e-calendar-weekline--compact-p)
                         (get-text-property (point) 'teams4e-calendar-inline-gap)))
               (origin (or (teams4e-calendar--find-item (if parent (list 'line day parent)
                                                          (teams4e-calendar-plan--item))) (point)))
               (next (if (> step 0) (seq-find (lambda (p) (> p origin)) rows)
                       (seq-find (lambda (p) (< p origin)) (reverse rows)))))
          (when next (goto-char next)))))))

(defun teams4e-calendar-weekline--reading-order ()
  "Return primary rows in date order rather than physical screen order."
  (cl-loop for i below teams4e-calendar-weekline--span
           for day = (teams4e-calendar--midnight teams4e-calendar-weekline--first i)
           for start = (teams4e-calendar--find-item (list 'line day 'date))
           append (cons start (teams4e-calendar-weekline--positions day))))

(defun teams4e-calendar-weekline--jump (property label &optional back)
  "Cycle through rows with PROPERTY named LABEL.  BACK reverses direction."
  (unless (teams4e-calendar-weekline--compact-p)
    (user-error "Choose Compact (=) in a 1, 2 or 3 day view"))
  (let* ((rows (delq nil (teams4e-calendar-weekline--reading-order)))
         (origin (teams4e-calendar--find-item (teams4e-calendar-plan--item)))
         (order (if back (reverse rows) rows))
         (from (memq origin order))
         (match (lambda (p) (get-text-property p property)))
         (target (or (seq-find match (cdr from)) (seq-find match order))))
    (unless target (user-error "No %s in the displayed days" label))
    (setq teams4e-calendar-weekline--clock nil)
    (goto-char target)))

(defun teams4e-calendar-weekline-next-reply ()
  "Next unanswered invitation in Compact, otherwise next page."
  (interactive)
  (if (teams4e-calendar-weekline--compact-p)
      (teams4e-calendar-weekline--jump 'teams4e-calendar-pending "unanswered invitations")
    (teams4e-calendar-plan-later)))

(defun teams4e-calendar-weekline-previous-reply ()
  "Previous unanswered invitation in Compact, otherwise previous page."
  (interactive)
  (if (teams4e-calendar-weekline--compact-p)
      (teams4e-calendar-weekline--jump 'teams4e-calendar-pending "unanswered invitations" t)
    (teams4e-calendar-plan-earlier)))

(defun teams4e-calendar-weekline-next-clash ()
  "Jump to the next group of overlapping meetings."
  (interactive)
  (teams4e-calendar-weekline--jump 'teams4e-calendar-conflict-start "conflicts"))

(defun teams4e-calendar-weekline-previous-clash ()
  "Jump to the previous group of overlapping meetings."
  (interactive)
  (teams4e-calendar-weekline--jump 'teams4e-calendar-conflict-start "conflicts" t))

(defun teams4e-calendar-weekline-next-gap ()
  "Jump to the next usable opening."
  (interactive)
  (teams4e-calendar-weekline--jump 'teams4e-calendar-plan-slot "openings"))

(defun teams4e-calendar-weekline-previous-gap ()
  "Jump to the previous usable opening."
  (interactive)
  (teams4e-calendar-weekline--jump 'teams4e-calendar-plan-slot "openings" t))

(defun teams4e-calendar-weekline-jump ()
  "Choose an invitation in these columns by date, time or subject."
  (interactive)
  (let* ((n 0)
         (choices
          (cl-loop for p in (teams4e-calendar-weekline--reading-order)
                   when (and p (get-text-property p 'teams4e-calendar-event))
                   collect (cons (format "%2d. %s" (cl-incf n) (get-text-property p 'help-echo))
                                 (get-text-property p 'teams4e-calendar-item))))
         (range teams4e-calendar-plan--range))
    (unless choices (user-error "No meetings in the displayed days"))
    (let* ((choice (completing-read "Meeting: " choices nil t))
           (pos (teams4e-calendar--find-item (cdr (assoc choice choices)))))
      (unless (and (equal range teams4e-calendar-plan--range) pos)
        (user-error "This view changed. Choose a meeting again"))
      (setq teams4e-calendar-weekline--clock nil)
      (goto-char pos))))

(defun teams4e-calendar-weekline-toggle-layout ()
  "Switch between Compact and time-aligned columns in this buffer."
  (interactive)
  (unless (teams4e-calendar-weekline--day-view-p)
    (user-error "Choose 1, 2 or 3 days first and leave search or preview"))
  (setq-local teams4e-calendar-weekline-layout
              (if (teams4e-calendar-weekline--compact-p) 'aligned 'compact))
  (teams4e-calendar-weekline--render))

(defun teams4e-calendar-weekline-gap ()
  "Switch between a meeting and its actual free interval, without editing."
  (interactive)
  (let* ((after (get-text-property (point) 'teams4e-calendar-gap-after))
         (target (or after (get-text-property (point) 'teams4e-calendar-inline-gap)))
         (day (get-text-property (point) 'teams4e-calendar-day-time))
         (pos (if (eq (point) (car teams4e-calendar-weekline--gap-return))
                  (cdr teams4e-calendar-weekline--gap-return)
                (and target (teams4e-calendar--find-item (list 'line day target))))))
    (unless pos (user-error "No adjacent opening here; / finds free time"))
    (setq teams4e-calendar-weekline--gap-return (and after (cons pos (point))))
    (goto-char pos)))

(defun teams4e-calendar-weekline-click (event)
  "Select an event, opening, or day heading in this window."
  (interactive "e")
  (mouse-set-point event)
  (when-let ((day (get-text-property (point) 'teams4e-calendar-day-time)))
    (let ((item (teams4e-calendar-plan--item)))
      (setq teams4e-calendar-weekline--clock nil)
      (teams4e-calendar-weekline--render (if (symbolp (nth 2 item)) (list 'line day nil) item)))))

(defun teams4e-calendar-weekline-find (&optional minutes)
  "Find future openings of MINUTES or longer.  Repeat to clear the search."
  (interactive (unless teams4e-calendar-weekline--minutes
                 (list (read-number "Uninterrupted minutes: " teams4e-calendar-weekline-minutes))))
  (unless (derived-mode-p 'teams4e-calendar-weekline-mode) (user-error "Open Weekline first"))
  (when (and minutes (not (and (integerp minutes) (> minutes 0))))
    (user-error "Enter a positive number of minutes"))
  (setq teams4e-calendar-weekline--minutes minutes teams4e-calendar-weekline--preview nil)
  (teams4e-calendar-weekline--render))

(defun teams4e-calendar-weekline-preview ()
  "Compare same-day alternatives for a meeting you organize, or return."
  (interactive)
  (let ((id (get-text-property (point) 'teams4e-calendar-event))
        (day (get-text-property (point) 'teams4e-calendar-day-time))
        (leaving teams4e-calendar-weekline--preview))
    (unless (and (derived-mode-p 'teams4e-calendar-weekline-mode) day id)
      (user-error "Select a timed meeting you organize"))
    (setq teams4e-calendar-weekline--preview (unless leaving id))
    (teams4e-calendar-weekline--render (list 'line day id))
    (unless (or leaving teams4e-calendar-weekline--preview)
      (user-error "No single move improves this opening for an editable meeting; r checks availability"))))

(defun teams4e-calendar-weekline--review ()
  "Stage a reviewed suggestion in the existing edit form, never submit it."
  (if (not teams4e-calendar-weekline--preview) (teams4e-calendar-weekline-preview)
    (pcase-let* ((`(,owner ,event) (teams4e-calendar--context))
                 (move (get-text-property (point) 'teams4e-calendar-move))
                 (day (get-text-property (point) 'teams4e-calendar-day-time))
                 (minutes teams4e-calendar-weekline--minutes))
      (unless (and (equal teams4e-calendar-plan--range (with-current-buffer owner (teams4e-calendar--key)))
                   (with-current-buffer owner
                     (and (teams4e-calendar-ui--complete-p)
                          (member move (teams4e-calendar-weekline--moves day event (teams4e-calendar-weekline--gaps day) minutes)))))
        (user-error "This option changed. Preview the meeting again"))
      (with-current-buffer (teams4e-calendar-edit)
        (teams4e-calendar-compose--set-interval (plist-get move :start) (plist-get move :end))
        (teams4e-calendar-compose--render)))))

(defun teams4e-calendar-weekline--open (span &optional compact)
  "Open SPAN dates and retain the selected occurrence.
When COMPACT is non-nil, leave search and force independent columns."
  (unless (derived-mode-p 'teams4e-calendar-mode 'teams4e-calendar-plan-mode)
    (let ((teams4e-calendar-start-layout 'compact) (teams4e-calendar-default-view 'week))
      (teams4e-calendar)))
  (let* ((owner (teams4e-calendar-plan--owner))
         (comparing (derived-mode-p 'teams4e-calendar-weekline-mode))
         (first (and comparing (< teams4e-calendar-weekline--span 7)
                     teams4e-calendar-weekline--first))
         (minutes (and (not compact) comparing teams4e-calendar-weekline--minutes))
         (id (get-text-property (point) 'teams4e-calendar-event))
         (time (or (get-text-property (point) 'teams4e-calendar-row-start)
                   (buffer-local-value 'teams4e-calendar--date owner)))
         (day (or (get-text-property (point) 'teams4e-calendar-day-time)
                  (teams4e-calendar--midnight time))))
    (with-current-buffer owner
      (when (eq teams4e-calendar--view 'day) (teams4e-calendar-week)))
    (teams4e-calendar-plan--open owner 'weekline #'teams4e-calendar-weekline-mode)
    (when compact (setq-local teams4e-calendar-weekline-layout 'compact))
    (setq teams4e-calendar-weekline--span span teams4e-calendar-weekline--first first
          teams4e-calendar-weekline--preview nil
          teams4e-calendar-weekline--minutes minutes teams4e-calendar-weekline--clock nil)
    (teams4e-calendar-weekline--render (list 'line day id (float-time time)))))

;;;###autoload
(defun teams4e-calendar-compact ()
  "Open the two-day Compact calendar, even with an aligned preference."
  (interactive)
  (teams4e-calendar-weekline--open 2 t))

;;;###autoload
(defun teams4e-calendar-one-day ()
  "See one local date at full width."
  (interactive) (teams4e-calendar-weekline--open 1))

;;;###autoload
(defun teams4e-calendar-two-days ()
  "Compare two local dates."
  (interactive) (teams4e-calendar-weekline--open 2))

;;;###autoload
(defun teams4e-calendar-three-days ()
  "Compare three local dates."
  (interactive) (teams4e-calendar-weekline--open 3))

;;;###autoload
(defun teams4e-calendar-weekline ()
  "Show a strip per day and the selected day's agenda."
  (interactive) (teams4e-calendar-weekline--open 7))

(defconst teams4e-calendar-weekline--keys
  '(("/" . teams4e-calendar-weekline-find)
    ("SPC" . teams4e-calendar-weekline-gap)
    ("TAB" . teams4e-calendar-weekline-preview)
    ("<tab>" . teams4e-calendar-weekline-preview)
    ("=" . teams4e-calendar-weekline-toggle-layout)
    ("H" . teams4e-calendar-plan-earlier) ("L" . teams4e-calendar-plan-later)
    ("[" . teams4e-calendar-weekline-previous-reply)
    ("]" . teams4e-calendar-weekline-next-reply)
    ("{" . teams4e-calendar-weekline-previous-clash)
    ("}" . teams4e-calendar-weekline-next-clash)
    ("p" . teams4e-calendar-weekline-previous-gap)
    ("n" . teams4e-calendar-weekline-next-gap)
    ("s" . teams4e-calendar-weekline-jump)))

(defvar teams4e-calendar-weekline-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map teams4e-calendar-plan-mode-map)
    (define-key map [mouse-1] #'teams4e-calendar-weekline-click)
    map))

(dolist (binding teams4e-calendar-weekline--keys)
  (let ((key (kbd (car binding))))
    (when (eq (lookup-key teams4e-calendar-weekline-mode-map key)
              (lookup-key teams4e-calendar-plan-mode-map key))
      (define-key teams4e-calendar-weekline-mode-map key (cdr binding)))))

(define-derived-mode teams4e-calendar-weekline-mode teams4e-calendar-plan-mode "Weekline"
  "Compare calendar days, remaining openings and local scheduling alternatives."
  (setq-local truncate-lines t
              header-line-format
              '(" " (:eval (or (get-text-property (point) 'help-echo)
                               "1/2/3 Days   7 Weekline   / Openings   ? Actions   q Agenda"))))
  (add-hook 'window-size-change-functions #'teams4e-calendar-weekline--resize nil t)
  (when (fboundp 'evil-local-set-key)
    (dolist (state '(normal motion))
      (dolist (binding teams4e-calendar-weekline--keys)
        (let ((key (kbd (car binding))))
          (evil-local-set-key state key (lookup-key teams4e-calendar-weekline-mode-map key)))))))

(with-eval-after-load 'evil
  (evil-set-initial-state 'teams4e-calendar-weekline-mode 'motion)
  (evil-make-overriding-map teams4e-calendar-weekline-mode-map 'motion))

(provide 'teams4e-calendar-weekline)
;;; teams4e-calendar-weekline.el ends here
