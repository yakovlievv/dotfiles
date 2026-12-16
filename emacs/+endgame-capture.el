;;; +endgame-capture.el --- capture, sessions and day creation for the endgame -*- lexical-binding: t; -*-

;; The emacs side of "the endgame" (roam note 9b510b89-c57e-40d3-b5b3-7807cd49e469):
;; the vault is the brain, everything else is a thin client. An area has
;; tasks, sessions, habits, projects and systems; this module is how things
;; get into the vault and how a day comes to exist:
;;
;; - capture, SPC SPC: i inbox (optionally with a date), t task (area picker),
;;   s session (area, time range, optional template). One implementation,
;;   `+endgame-capture', for the menu, the phone and the calendar
;; - a session is a plain heading with a timed stamp and its area, no keyword
;;   (a lesson keeps its keyword: an area's SESSION_STATES make it a session);
;;   its steps come from a session template (`+endgame-templates-file')
;; - `+endgame-day-ensure': creates any day without asking anything, then
;;   moves that day's staged items from upcoming into its DO list and gives
;;   it its night's Sleep heading (`+sleep-ensure-night', +sleep.el).
;;   Making a day by hand (`+org-journal-init-day') does the same
;; - the areas registry (`+endgame-areas'), a clocktable per area from its
;;   SOURCES (dynamic block `endgame-areas') and planned vs clocked minutes
;;
;; It builds on the doom config's `+org-journal-*' functions, so it loads
;; after them, at the end of the config. The functions the server calls
;; through emacsclient (`+endgame-capture-json', `+endgame-day-ensure',
;; `+endgame-areas-json', `+endgame-areas-report-json') never prompt, save the
;; buffers they change and return a JSON string.

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'org)
(require 'org-clock)

(defvar org-time-was-given)             ; set by `org-read-date' when bound
(defvar org-end-time-was-given)
(defvar org-journal-dir)
(defvar org-journal-carryover-items)
(defvar org-journal-find-file-fn)
(defvar org-journal-hide-entries-p)
(defvar org-journal-enable-agenda-integration)
(declare-function org-journal-new-entry "org-journal")
(declare-function org-journal--get-entry-path "org-journal")
(declare-function +journal--day-time "config")
(declare-function +org-journal-init-day "config")
(declare-function +sleep--source "+sleep")
(declare-function +sleep--add-days "+sleep")
(declare-function +sleep-ensure-night "+sleep")
(declare-function +sleep-log-night "+sleep")
(declare-function +sleep-put-morning "+sleep")

;;; Where things live

(defvar +endgame-vault-dir (expand-file-name "~/org/")
  "The vault. `file:' sources in the areas note are relative to it.")

(defvar +endgame-areas-file
  (expand-file-name "roam/20261031030150-areas.org" +endgame-vault-dir)
  "The areas note: level 1 headings are categories, level 2 headings areas.")

(defvar +endgame-upcoming-file
  (expand-file-name "roam/20261031030202-upcoming.org" +endgame-vault-dir)
  "The staging note: day-own items for a day that doesn't exist yet.")

(defvar +endgame-tasks-file
  (expand-file-name "roam/20261031024752-tasks.org" +endgame-vault-dir)
  "The tasks note, with the Inbox, Errands and Events headings.
Raw captures go at the end of Inbox.")

;;; Small helpers

(defun +endgame--id-find-fallback-a (fn id &optional markerp)
  "Around `org-id-find': when the id cache doesn't know ID, find its file
with ripgrep, record it and look again. `org-id-locations' is a shared
cache that daemons never rescan, so a note made on another machine (the
routines note was) is unknown to them."
  (or (funcall fn id markerp)
      (when-let* ((id (and id (format "%s" id)))
                  ((string-match-p "\\`[[:alnum:]-]+\\'" id))
                  ((executable-find "rg"))
                  (file (car (ignore-errors
                               (process-lines "rg" "-l" "-m1" "--glob" "*.org"
                                              (concat "^\\s*:ID:\\s+" (regexp-quote id) "\\s*$")
                                              (expand-file-name +endgame-vault-dir))))))
        (org-id-add-location id file)
        (funcall fn id markerp))))

(advice-add 'org-id-find :around #'+endgame--id-find-fallback-a)

(defun +endgame--date-time (&optional date)
  "DATE (\"YYYY-MM-DD\") as a time at noon; nil is org's today."
  (if date
      (progn
        (unless (string-match-p "\\`[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\'" date)
          (error "Not a YYYY-MM-DD date: %S" date))
        (pcase-let ((`(,y ,m ,d) (mapcar #'string-to-number (split-string date "-"))))
          (encode-time 0 0 12 d m y)))
    (pcase-let ((`(,m ,d ,y) (calendar-gregorian-from-absolute (org-today))))
      (encode-time 0 0 12 d m y))))

(defun +endgame--date (time)
  "TIME as \"YYYY-MM-DD\"."
  (format-time-string "%Y-%m-%d" time))

(defun +endgame--today ()
  "Org's today (it ends at `org-extend-today-until') as \"YYYY-MM-DD\"."
  (+endgame--date (+endgame--date-time)))

(defun +endgame--buffer (file)
  "A buffer visiting FILE, re-read first if the file changed under it.
Syncthing and vault-api write these files too: editing a stale buffer
asks first, which from the server is an error."
  (let ((buf (find-buffer-visiting file)))
    (if (not buf)
        (find-file-noselect file)
      (when (and (file-exists-p file)
                 (not (buffer-modified-p buf))
                 (not (verify-visited-file-modtime buf)))
        (with-current-buffer buf (revert-buffer t t t)))
      buf)))

(defvar +endgame--saved nil
  "Files saved while the innermost `+endgame--saving' ran, newest first.")

(defvar +endgame--recording nil
  "Non-nil while `+endgame--saving' runs: saves go into `+endgame--saved'.")

(defun +endgame--record-save-a (&rest _)
  "After `basic-save-buffer': inside `+endgame--saving', remember the file.
An advice, not `after-save-hook': org buffers here carry a local value."
  (when (and +endgame--recording (buffer-file-name)
             (file-in-directory-p (buffer-file-name) +endgame-vault-dir))
    (cl-pushnew (buffer-file-name) +endgame--saved :test #'equal)))

(advice-add 'basic-save-buffer :after #'+endgame--record-save-a)

(defmacro +endgame--saving (&rest body)
  "Run BODY, then save every file buffer it left modified.
Buffers that already had unsaved changes are left alone. Every file
saved meanwhile (by BODY too) ends up in `+endgame--saved'."
  (declare (indent 0))
  (let ((dirty (make-symbol "dirty")))
    `(let ((,dirty (seq-filter #'buffer-modified-p (buffer-list)))
           (+endgame--recording t)
           ;; org-journal's after-save hook would customize-save
           ;; `org-agenda-files' into custom.el; the config builds that
           ;; list with ripgrep anyway
           (org-journal-enable-agenda-integration nil))
       (prog1 (progn ,@body)
         (dolist (buf (buffer-list))
           (when (and (buffer-file-name buf)
                      (buffer-modified-p buf)
                      (not (memq buf ,dirty)))
             (with-current-buffer buf (save-buffer))))))))

(defun +endgame--relative (file)
  "FILE relative to the vault when it's inside it."
  (let ((root (file-truename +endgame-vault-dir))
        (file (file-truename file)))
    (if (string-prefix-p root file) (substring file (length root)) file)))

(defun +endgame--json (value)
  "VALUE as a JSON string."
  (let ((json-encoding-pretty-print nil))
    (json-encode value)))

(defun +endgame--rg-files (regexp paths)
  "Files under PATHS (files or directories) with a line matching REGEXP.
ripgrep, over .org files outside templates/ and config/, sorted."
  (when-let* ((rg (executable-find "rg"))
              (paths (seq-filter #'file-exists-p paths)))
    (with-temp-buffer
      (apply #'call-process rg nil t nil
             "--files-with-matches" "--no-messages"
             "--glob" "*.org" "--glob" "!**/templates/**" "--glob" "!**/config/**"
             "-e" regexp paths)
      (sort (split-string (buffer-string) "\n" t) #'string<))))

;;; Timestamps

(defun +endgame--format-stamp (time &optional with-time end)
  "Active timestamp of TIME; WITH-TIME adds its time, END (\"HH:MM\") a range."
  (let ((s (format-time-string (org-time-stamp-format with-time) time)))
    (if (and with-time end)
        (concat (substring s 0 -1) "-" end ">")
      s)))

(defun +endgame--stamp (input &optional default fixed-day)
  "Active timestamp for INPUT, read the way org's date prompt reads it.
\"mon 2pm\", \"mon 14:00-14:45\", \"mon 2pm+0:45\", \"fri\", \"+2d\"; a
bare time (\"9:00\") is on DEFAULT's day (a time, default today). With
FIXED-DAY a time that has passed today stays today. The stamp has a
time only when INPUT gave one."
  (let ((org-time-was-given nil)
        (org-end-time-was-given nil)
        (org-read-date-prefer-future (if fixed-day nil org-read-date-prefer-future)))
    (let ((time (org-read-date nil t input nil default)))
      (+endgame--format-stamp time org-time-was-given org-end-time-was-given))))

(defun +endgame--read-stamp (prompt &optional default require-time)
  "Ask for a timestamp with org's date prompt (and calendar) after PROMPT.
DEFAULT is the time it starts at. REQUIRE-TIME: no time is an error."
  (let ((org-time-was-given nil)
        (org-end-time-was-given nil))
    (let ((time (org-read-date require-time t nil prompt default)))
      (when (and require-time (not org-time-was-given))
        (user-error "That needs a time, e.g. 14:00-15:00 or mon 2pm+0:45"))
      (+endgame--format-stamp time org-time-was-given org-end-time-was-given))))

(defun +endgame--stamp-range (stamp)
  "(DATE START END MINUTES) of the active timestamp (or range) STAMP.
DATE is \"YYYY-MM-DD\", START and END \"HH:MM\" or nil, MINUTES the
length when it has both, else nil."
  (let* ((ts (org-timestamp-from-string stamp))
         (p (lambda (k) (org-element-property k ts)))
         (start (and (funcall p :hour-start)
                     (format "%02d:%02d" (funcall p :hour-start) (funcall p :minute-start))))
         (range (and start (funcall p :hour-end)
                     (or (memq (funcall p :type) '(active-range inactive-range))
                         (not (and (= (funcall p :hour-start) (funcall p :hour-end))
                                   (= (funcall p :minute-start) (funcall p :minute-end)))))))
         (end (and range (format "%02d:%02d" (funcall p :hour-end) (funcall p :minute-end)))))
    (list (format "%04d-%02d-%02d" (funcall p :year-start) (funcall p :month-start) (funcall p :day-start))
          start end
          (and range (round (/ (float-time (time-subtract (org-timestamp-to-time ts t)
                                                          (org-timestamp-to-time ts)))
                               60))))))

(defun +endgame-entry-stamp (&optional pom)
  "The first plain active timestamp (or range) of the entry at POM, or nil.
Searched in the heading and the body before the first child; planning
lines (SCHEDULED, DEADLINE) and property lines don't count."
  (org-with-point-at (or pom (point))
    (org-with-wide-buffer
     (org-back-to-heading t)
     (let ((end (save-excursion (outline-next-heading) (point)))
           found)
       (while (and (not found) (re-search-forward org-tsr-regexp end t))
         (unless (save-excursion
                   (beginning-of-line)
                   (looking-at-p (concat "[ \t]*\\(?:" org-keyword-time-regexp
                                         "\\|:[^ \t\n]+:\\)")))
           (setq found (match-string-no-properties 0))))
       found))))

(defun +endgame-entry-time-range (&optional pom)
  "(DATE START END MINUTES) of the entry at POM's timestamp, see `+endgame--stamp-range'.
Nil when the entry has no plain active timestamp."
  (when-let* ((stamp (+endgame-entry-stamp pom)))
    (+endgame--stamp-range stamp)))

(defun +endgame--title ()
  "The heading at point without keyword, priority, tags or cookies."
  (string-trim
   (replace-regexp-in-string "\\[[0-9]*\\(?:%\\|/[0-9]*\\)\\]" ""
                             (substring-no-properties (org-get-heading t t t t)))))

(defun +endgame--today-stamp ()
  "Today's date stamp, for capture templates: org's today, not the clock's."
  (+endgame--format-stamp (+endgame--date-time)))

;;; Capture: SPC SPC

;; Three things are created: an inbox item (a TODO, optionally with a date),
;; a task (a TODO of an area, optionally with a date) and a session (a timed
;; block of an area, optionally from a template). `+endgame-capture' makes
;; each of them, in this one place, for everybody: the menu below, the phone
;; and the calendar (vault-api and vault-caldav ask through
;; `+endgame-capture-json'), so an item looks the same whoever made it.

(defvar +endgame-inbox-heading "Inbox"
  "The level 1 heading of the tasks note that raw captures go under.")

(defvar +endgame-tasks-heading "tasks"
  "The level 1 heading of the tasks note that the tasks of an area go under.")

(defconst +endgame-capture-kinds '("inbox" "task" "session"))

(defun +endgame--invalid (fmt &rest args)
  "Refuse a capture with a reason the caller can show (the server's 400)."
  (error "[invalid] %s" (apply #'format fmt args)))

(defun +endgame--shift-levels (text delta)
  "TEXT with every heading moved DELTA levels."
  (if (zerop delta)
      text
    (replace-regexp-in-string
     "^\\(\\*+\\) "
     (lambda (m) (concat (make-string (max 1 (+ (length (match-string 1 m)) delta)) ?*) " "))
     text t t)))

(defun +endgame--text-level (text)
  "Level of the first heading in TEXT, or 1."
  (if (string-match "^\\(\\*+\\) " text) (length (match-string 1 text)) 1))

(defun +endgame--uid ()
  "A fresh :CALDAV_UID: value. Set when a session is made, so the calendar
keeps knowing it when it moves (upcoming → day, a refile, a new title)."
  (org-id-uuid))

(defun +endgame--timed-p (stamp)
  "Non-nil when STAMP has a time of day."
  (string-match-p " [0-9]\\{1,2\\}:[0-9]\\{2\\}" stamp))

(defun +endgame--hhmm (s)
  "S (\"9:30\", \"09:30\") as \"09:30\"; refuses anything else."
  (unless (and (stringp s) (string-match "\\`\\([0-9]\\{1,2\\}\\):\\([0-9]\\{2\\}\\)\\'" s)
               (< (string-to-number (match-string 1 s)) 24)
               (< (string-to-number (match-string 2 s)) 60))
    (+endgame--invalid "bad time %S (want HH:MM)" s))
  (format "%02d:%s" (string-to-number (match-string 1 s)) (match-string 2 s)))

(defun +endgame--capture-stamp (date time end repeater)
  "The active timestamp of DATE (\"YYYY-MM-DD\"), with TIME and END (\"HH:MM\")
and a REPEATER (\"+1w\") when given."
  (unless (and (stringp date) (string-match-p "\\`[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\'" date))
    (+endgame--invalid "bad date %S (want YYYY-MM-DD)" date))
  (when (and end (not time)) (+endgame--invalid "end needs time"))
  (let* ((time (and time (+endgame--hhmm time)))
         (end (and end (+endgame--hhmm end))))
    (when (and time end (string> time end)) (+endgame--invalid "end must be after time"))
    (let ((stamp (+endgame--moved-stamp (+endgame--format-stamp (+endgame--date-time date)) date time end)))
      (cond ((not repeater) stamp)
            ((string-match-p "\\`[.+]?\\+[0-9]+[hdwmy]\\'" repeater)
             (concat (substring stamp 0 -1) " " repeater ">"))
            (t (+endgame--invalid "bad repeater %S" repeater))))))

(defun +endgame--tag-suffix (tags)
  "TAGS as the end of a heading line: \" :a:b:\", or \"\"."
  (if tags (concat " :" (string-join (delete-dups (copy-sequence tags)) ":") ":") ""))

(defun +endgame--props-text (props)
  "PROPS, an alist of (KEY . VALUE), as drawer lines. The keys a capture owns are refused."
  (mapconcat
   (lambda (kv)
     (let ((key (upcase (format "%s" (car kv))))
           (val (string-trim (replace-regexp-in-string "[ \t\n]+" " " (format "%s" (cdr kv))))))
       (unless (and (string-match-p "\\`[A-Z0-9_-]+\\'" key)
                    (not (member key '("ID" "AREA" "CREATED" "STYLE"))))
         (+endgame--invalid "property %s can't be set here" key))
       (format ":%s: %s\n" key val)))
   props ""))

(defun +endgame--capture-area (tag)
  "The area alist for TAG; TAG nil: the area with FALLBACK: yes. Refuses an unknown one."
  (let ((areas (+endgame-areas)))
    (if tag
        (or (+endgame--area tag)
            (+endgame--invalid "no area \"%s\". Areas: %s" tag
                               (mapconcat (lambda (a) (alist-get 'tag a)) areas ", ")))
      (or (seq-find (lambda (a) (eq t (alist-get 'fallback a))) areas)
          (+endgame--invalid "needs an area (no area has FALLBACK: yes)")))))

;;; Session templates

(defvar +endgame-templates-file
  (expand-file-name "roam/20261123220000-session_templates.org" +endgame-vault-dir)
  "The session templates note: every level 1 heading is a template, its
checklist the steps of a session (before, during, after).")

(defun +endgame-template-names ()
  "The templates of `+endgame-templates-file', in file order."
  (when (file-exists-p +endgame-templates-file)
    (with-current-buffer (+endgame--buffer +endgame-templates-file)
      (org-with-wide-buffer
       (org-map-entries #'+endgame--title "LEVEL=1")))))

(defun +endgame--template-steps (name)
  "The steps of template NAME (any case), boxes unticked. The text before the
first step stays in the note."
  (unless (file-exists-p +endgame-templates-file)
    (+endgame--invalid "there is no session templates note"))
  (with-current-buffer (+endgame--buffer +endgame-templates-file)
    (org-with-wide-buffer
     (let ((pos (catch 'found
                  (org-map-entries (lambda ()
                                     (when (string-equal-ignore-case (+endgame--title) (string-trim name))
                                       (throw 'found (point))))
                                   "LEVEL=1")
                  nil)))
       (unless pos
         (+endgame--invalid "no session template \"%s\". Templates: %s" name
                            (string-join (+endgame-template-names) ", ")))
       (goto-char pos)
       (let* ((end (save-excursion (org-end-of-subtree t t) (point)))
              (first (save-excursion
                       (org-end-of-meta-data t)
                       (if (re-search-forward "^[ \t]*\\(?:[-+]\\|[0-9]+[.)]\\) \\[[ X-]\\]" end t)
                           (line-beginning-position)
                         end))))
         (string-trim-right
          (replace-regexp-in-string
           "^\\([ \t]*\\(?:[-+]\\|[0-9]+[.)]\\) \\)\\[[X-]\\]" "\\1[ ]"
           (buffer-substring-no-properties first end))))))))

;;; The three kinds

(defun +endgame--task-text (kind title area-tag date time end repeater tags props body)
  "A TODO as a level 1 heading: an inbox item (no area) or a task of AREA-TAG.
DATE gives it a SCHEDULED. Without a :CALDAV_UID: in PROPS it gets an :ID:."
  (let ((uid (cdr (assoc "CALDAV_UID" props))))
    (concat "* TODO " title
            (+endgame--tag-suffix (append (and (equal kind "task") (list area-tag)) tags))
            "\n"
            (if date (format "SCHEDULED: %s\n" (+endgame--capture-stamp date time end repeater)) "")
            ":PROPERTIES:\n"
            (if uid "" (format ":ID: %s\n" (org-id-uuid)))
            (format ":CREATED: %s\n" (format-time-string "[%Y-%m-%d %a %H:%M]"))
            (+endgame--props-text props)
            ":END:\n"
            (if body (concat body "\n") ""))))

(defun +endgame--session-text (tag stamp &optional title template props body tags)
  "A fresh session for area TAG at STAMP, as a level 1 heading.
A plain heading, no keyword: the stamp, a [/] cookie when TEMPLATE brings
steps, the area as its tag, :AREA: and a :CALDAV_UID: (PROPS may name one),
then TEMPLATE's steps and BODY."
  (let* ((steps (and template (+endgame--template-steps template)))
         (uid (or (cdr (assoc "CALDAV_UID" props)) (+endgame--uid)))
         (props (seq-remove (lambda (kv) (equal (upcase (format "%s" (car kv))) "CALDAV_UID")) props)))
    (concat "* " (or title (concat tag " session")) " " stamp
            (if steps " [/]" "")
            (+endgame--tag-suffix (cons tag tags))
            "\n:PROPERTIES:\n:AREA: " tag "\n:CALDAV_UID: " uid "\n"
            (+endgame--props-text props)
            ":END:\n"
            (if steps (concat steps "\n") "")
            (if body (concat body "\n") ""))))

(defun +endgame--place-day-item (text date &optional ask)
  "Put TEXT (a level 1 heading) into DATE's DO list, or into upcoming when the
day has no note. Returns `day' or `upcoming'. Without ASK (the server, the
calendar) a day is never made: the item waits in upcoming until the day is
made. ASK (SPC SPC) makes a day that isn't in the future first, sleep and
morning questions included."
  (let ((day (+endgame--day-marker date)))
    (cond (day
           (+endgame--append-to-do-list day (list text))
           'day)
          ((or (not ask) (string> date (+endgame--today)))
           (+endgame--append-to-upcoming text)
           'upcoming)
          (t
           (+endgame--append-to-do-list (+endgame--ensure-day date ask) (list text))
           'day))))

(defun +endgame--append-under-heading (file heading text)
  "Append TEXT (a level 1 heading) as the last child of the level 1 heading HEADING of FILE."
  (with-current-buffer (+endgame--buffer file)
    (org-with-wide-buffer
     (goto-char (point-min))
     (unless (re-search-forward (format "^\\* +%s\\(?:[ \t]+:[^ \t\n]*:\\)?[ \t]*$" (regexp-quote heading)) nil t)
       (+endgame--invalid "no \"* %s\" heading in %s" heading (file-name-nondirectory file)))
     (org-back-to-heading t)
     (let ((level (org-current-level)))
       (goto-char (save-excursion (org-end-of-subtree t t)))
       (unless (bolp) (insert "\n"))
       (insert (string-trim-right (+endgame--shift-levels text (- (1+ level) (+endgame--text-level text))))
               "\n")))))

(defun +endgame--find-prop (buffer key value)
  "Marker at the heading in BUFFER whose drawer has KEY: VALUE, or nil."
  (with-current-buffer buffer
    (org-with-wide-buffer
     (goto-char (point-min))
     (when (re-search-forward (format "^[ \t]*:%s:[ \t]+%s[ \t]*$" key (regexp-quote value)) nil t)
       (org-back-to-heading t)
       (point-marker)))))

(defun +endgame-capture (kind req &optional ask)
  "Create one item of KIND (\"inbox\", \"task\" or \"session\") from REQ, an alist:
title, area (a tag), date (\"YYYY-MM-DD\"), time and end (\"HH:MM\"), repeater
(\"+1w\"), template (a session template), tags (a list), body, props (an
alist of drawer properties, e.g. CALDAV_UID, ALERT, LOCATION).
Inbox: title, optionally a date. Task: the same plus an area (default: the
FALLBACK area). Session: an area and a time; date defaults to org's today.
Asks nothing and saves nothing (the caller saves). Returns an alist:
where (\"inbox\" \"tasks\" \"day\" \"upcoming\"), file, line, id, uid."
  (unless (member kind +endgame-capture-kinds)
    (+endgame--invalid "kind must be one of %s" (string-join +endgame-capture-kinds ", ")))
  (let* ((get (lambda (k)
                (let ((v (alist-get k req)))
                  (and (stringp v) (not (string-empty-p (string-trim v))) (string-trim v)))))
         (title (let ((s (funcall get 'title)))
                  (and s (string-trim (replace-regexp-in-string "[ \t\n]+" " " (replace-regexp-in-string "\\`\\*+[ \t]*" "" s))))))
         (tags (mapcar (lambda (tg)
                         (if (string-match-p "\\`[[:alnum:]_@#%]+\\'" tg) tg
                           (+endgame--invalid "bad tag %S" tg)))
                       (alist-get 'tags req)))
         (body (let ((b (funcall get 'body)))
                 (when (and b (string-match-p "^\\*+[ \t]" b)) (+endgame--invalid "body can't contain headings"))
                 b))
         (props (mapcar (lambda (kv) (cons (format "%s" (car kv)) (cdr kv))) (alist-get 'props req)))
         (date (funcall get 'date)) (time (funcall get 'time)) (end (funcall get 'end))
         (repeater (funcall get 'repeater))
         where text buffer find)
    (pcase kind
      ((or "inbox" "task")
       (unless title (+endgame--invalid "title is required"))
       (let* ((area (and (equal kind "task") (+endgame--capture-area (funcall get 'area))))
              (tag (and area (alist-get 'tag area))))
         (setq text (+endgame--task-text kind title tag date time end repeater tags props body)
               where (if area "tasks" "inbox")
               buffer (+endgame--buffer +endgame-tasks-file))
         (+endgame--append-under-heading +endgame-tasks-file (if area +endgame-tasks-heading +endgame-inbox-heading) text)
         (setq find (cons "ID" (and (string-match ":ID: \\(\\S-+\\)" text) (match-string 1 text))))
         (when-let* ((uid (cdr (assoc "CALDAV_UID" props)))) (setq find (cons "CALDAV_UID" uid)))))
      ("session"
       (let* ((area (+endgame--capture-area (funcall get 'area)))
              (tag (alist-get 'tag area))
              (date (or date (+endgame--today)))
              (_ (unless time (+endgame--invalid "a session needs a time")))
              (stamp (+endgame--capture-stamp date time end repeater)))
         (setq text (+endgame--session-text tag stamp title (funcall get 'template) props body tags)
               where (symbol-name (+endgame--place-day-item text date ask))
               buffer (if (equal where "day")
                          (marker-buffer (+endgame--day-marker date))
                        (+endgame--buffer +endgame-upcoming-file))
               find (cons "CALDAV_UID" (and (string-match ":CALDAV_UID: \\(\\S-+\\)" text) (match-string 1 text)))))))
    (let ((m (or (+endgame--find-prop buffer (car find) (cdr find))
                 (error "Lost the %s I just made" kind))))
      `((where . ,where)
        (file . ,(buffer-file-name (marker-buffer m)))
        (line . ,(with-current-buffer (marker-buffer m) (org-with-wide-buffer (line-number-at-pos m))))
        (id . ,(org-entry-get m "ID"))
        (uid . ,(org-entry-get m "CALDAV_UID"))))))

(defun +endgame-capture-json (json)
  "`+endgame-capture' for the server: JSON is {kind, title, area, date, time,
end, repeater, template, tags, body, props}. Asks nothing, saves what it
changes, returns {where, file, line, id, uid, files}. A refused capture is
an error starting [invalid]: the server's 400."
  (let ((inhibit-interaction t)
        (+endgame--saved nil)
        (req (json-parse-string json :object-type 'alist :array-type 'list
                                :null-object nil :false-object nil))
        result)
    (+endgame--saving
      (setq result (+endgame-capture (or (alist-get 'kind req) "") req)))
    (+endgame--json
     (append result `((files . ,(vconcat (mapcar #'+endgame--relative (reverse +endgame--saved)))))))))

;; The menu: SPC SPC

(defun +endgame--ask-title (prompt)
  "A non-empty title, asked after PROMPT."
  (let ((title (string-trim (read-string prompt))))
    (when (string-empty-p title) (user-error "Empty title"))
    title))

(defun +endgame--ask-date ()
  "An optional date (\"YYYY-MM-DD\"): empty for none; fri, +2d, 11-05 work."
  (let ((in (string-trim (read-string "Date (empty for none; fri, +2d, 11-05): "))))
    (unless (string-empty-p in)
      (car (+endgame--stamp-range (+endgame--stamp in))))))

(defun +endgame--read-template (&optional tag)
  "Pick a session template, or none; TAG's default one is offered first. Returns its name or nil."
  (let* ((names (+endgame-template-names))
         (dflt (and tag (alist-get 'template (+endgame--area tag))))
         (pick (and names
                    (completing-read (format "Template%s: " (if dflt (format " (default %s)" dflt) ""))
                                     (cons "(none)" names) nil t nil nil (or dflt "(none)")))))
    (and pick (not (equal pick "(none)")) pick)))

(defun +endgame/capture ()
  "Capture: i inbox, t task, s session."
  (interactive)
  (pcase (read-char-choice "Capture: [i]nbox  [t]ask  [s]ession  " '(?i ?t ?s))
    (?i (+endgame--capture-say
         "inbox" `((title . ,(+endgame--ask-title "Inbox: ")) (date . ,(+endgame--ask-date)))))
    (?t (let* ((area (+endgame--read-area))
               (title (+endgame--ask-title "Task: ")))
          (+endgame--capture-say "task" `((area . ,area) (title . ,title) (date . ,(+endgame--ask-date))))))
    (?s (call-interactively #'+endgame/session))))

(defun +endgame--capture-say (kind req)
  "Capture KIND from REQ, save, and say where it went."
  (let ((r (+endgame--saving (+endgame-capture kind req t))))
    (message "%s captured in %s" kind (alist-get 'where r))))

(with-eval-after-load 'org-capture
  ;; Doom's own templates are no capture menu any more: SPC SPC is this module's.
  (setq org-capture-templates nil))

;;; Copies in a day: DO list, staging

(defun +endgame--append-to-do-list (day texts)
  "Append TEXTS (org subtrees, any level) to the DO list of DAY.
DAY is a marker at a journal day heading; a missing DO list is made.
Each text is shifted to sit under the DO list; the cookies are updated."
  (with-current-buffer (marker-buffer day)
    (org-with-wide-buffer
     (goto-char day)
     (let ((level (org-current-level))
           (end (save-excursion (org-end-of-subtree t t))))
       (unless (re-search-forward (format "^\\*\\{%d\\} DO list\\b" (1+ level)) end t)
         (goto-char end)
         (unless (bolp) (insert "\n"))
         (insert (make-string (1+ level) ?*) " DO list [0/0]\n")
         (forward-line -1))
       (org-back-to-heading t)
       (let ((do-list (point-marker)))
         (goto-char (save-excursion (org-end-of-subtree t t)))
         (unless (bolp) (insert "\n"))
         (let ((start (point)))
           (dolist (text texts)
             (insert (string-trim-right
                      (+endgame--shift-levels text (- (+ level 2) (+endgame--text-level text))))
                     "\n"))
           (let ((stop (point-marker)))   ; the copies' own cookies
             (goto-char start)
             (while (< (point) stop)
               (when (org-at-heading-p) (org-update-statistics-cookies nil))
               (forward-line 1))
             (set-marker stop nil)))
         (goto-char do-list)            ; the DO list's own cookie
         (org-update-statistics-cookies nil)
         (set-marker do-list nil))))))

(defun +endgame--append-to-day (day texts)
  "Insert TEXTS (org subtrees, any level) as children of the journal DAY (a marker).
They go right after the day's DO list, or last when it has none: next to
the DO list, never inside it (a night's Sleep heading)."
  (with-current-buffer (marker-buffer day)
    (org-with-wide-buffer
     (goto-char day)
     (let* ((level (org-current-level))
            (end (save-excursion (org-end-of-subtree t t) (point))))
       (if (re-search-forward (format "^\\*\\{%d\\} DO list\\b" (1+ level)) end t)
           (org-end-of-subtree t t)
         (goto-char end))
       (unless (bolp) (insert "\n"))
       (dolist (text texts)
         (insert (string-trim-right
                  (+endgame--shift-levels text (- (1+ level) (+endgame--text-level text))))
                 "\n"))))))

(defun +endgame--append-to-upcoming (text)
  "Append TEXT as a top-level heading at the end of the upcoming note."
  (with-current-buffer (+endgame--buffer +endgame-upcoming-file)
    (org-with-wide-buffer
     (goto-char (point-max))
     (unless (bolp) (insert "\n"))
     (unless (save-excursion (forward-line -1) (looking-at-p "[ \t]*$"))
       (insert "\n"))
     (let ((start (point)))
       (insert (string-trim-right (+endgame--shift-levels text (- 1 (+endgame--text-level text))))
               "\n")
       (goto-char start)
       (org-update-statistics-cookies nil)))))

(defun +endgame--entry-date (pom)
  "\"YYYY-MM-DD\" of the entry at POM: its first plain active timestamp's day,
else its SCHEDULED day (a weekly reset copy), else nil."
  (or (car (+endgame-entry-time-range pom))
      (when-let* ((s (org-entry-get pom "SCHEDULED")))
        (car (+endgame--stamp-range s)))))

(defun +endgame-stage-into-day (day)
  "Move the upcoming note's items for DAY into DAY's DO list.
DAY is a marker at a journal day heading. An item is a top-level heading
of the upcoming note whose first plain active timestamp (or, without
one, its SCHEDULED) falls on that day; it keeps its whole subtree, properties and :CALDAV_UID: included,
and is deleted from the upcoming note. A night's Sleep copy (:SLEEP_ID:)
is matched by the day after its :NIGHT: instead (a night lives on the
day I wake up), and becomes a child of the day, not a DO list item. Returns how
many moved."
  (let ((date (with-current-buffer (marker-buffer day)
                (org-with-wide-buffer
                 (goto-char day)
                 (+endgame--date (+journal--day-time)))))
        texts sleep)
    (when (file-exists-p +endgame-upcoming-file)
      (with-current-buffer (+endgame--buffer +endgame-upcoming-file)
        (org-with-wide-buffer
         (let (regions)
           (goto-char (point-min))
           (while (re-search-forward "^\\* " nil t)
             (let* ((beg (line-beginning-position))
                    (night (and (org-entry-get beg "SLEEP_ID") (org-entry-get beg "NIGHT"))))
               (when (equal (if night (+sleep--add-days night 1) (+endgame--entry-date beg)) date)
                 (push (list beg (save-excursion (goto-char beg) (org-end-of-subtree t t) (point)) night)
                       regions))))
           ;; bottom first, so the earlier regions stay where they are
           (pcase-dolist (`(,beg ,end ,night) regions)
             (let ((text (buffer-substring-no-properties beg end)))
               (if night (push text sleep) (push text texts)))
             (delete-region beg end)))))
      (when texts
        (+endgame--append-to-do-list day texts))
      (when sleep
        (+endgame--append-to-day day sleep)))
    (+ (length texts) (length sleep))))

(defun +endgame--merge-do-lists (day)
  "Fold DAY's extra DO lists into its first one. Returns how many went.
Carryover brings the old day's DO list heading along with its items, and
day setup then makes the new day's own, so a fresh day had two."
  (with-current-buffer (marker-buffer day)
    (org-with-wide-buffer
     (goto-char day)
     (let ((re (format "^\\*\\{%d\\} DO list\\b" (1+ (org-current-level))))
           (end (save-excursion (org-end-of-subtree t t) (point-marker)))
           bodies)
       (when (re-search-forward re end t)
         (while (re-search-forward re end t)
           (let ((beg (line-beginning-position))
                 (stop (save-excursion (org-end-of-subtree t t) (point))))
             (push (buffer-substring-no-properties (min stop (1+ (line-end-position))) stop) bodies)
             (delete-region beg stop)
             (goto-char beg))))
       (set-marker end nil)
       (setq bodies (seq-remove (lambda (b) (string-blank-p b)) (nreverse bodies)))
       (when bodies (+endgame--append-to-do-list day bodies))
       (length bodies)))))

(defun +endgame--sleep-source-buffer ()
  "The buffer of the sleep source note (+sleep.el), or nil."
  (ignore-errors (marker-buffer (+sleep--source))))

(defun +endgame--sleep-ensure-night (date)
  "`+sleep-ensure-night' for a new day DATE: the night that ends that
morning (the day before DATE) lives on DATE. A broken sleep source is
reported, not fatal: the day is made anyway."
  (condition-case err
      (+sleep-ensure-night (+sleep--add-days date -1))
    (error (message "Sleep: no Sleep heading for %s: %s" date (error-message-string err))
           nil)))

(defvar +endgame--no-staging nil
  "Non-nil: day setup leaves the staging move to its caller.")

(defun +endgame--init-day-a (fn &rest args)
  "Around `+org-journal-init-day': a day that has just been set up gets its staged items."
  (let* ((day (save-excursion
                (while (and (org-current-level) (> (org-current-level) 1))
                  (org-up-heading-safe))
                (and (org-at-heading-p) (point-marker))))
         (fresh (and day (not (org-entry-get day "ID"))))
         (others (lambda ()
                   (seq-filter
                    (lambda (b) (and b (not (eq b (marker-buffer day)))))
                    (list (find-buffer-visiting +endgame-upcoming-file)
                          (+endgame--sleep-source-buffer)))))
         (dirty (and fresh (seq-filter #'buffer-modified-p (funcall others)))))
    ;; unwind-protect: a C-g or error in the day prompts must not leave last
    ;; night's copy behind in upcoming
    (unwind-protect (apply fn args)
      (when (and fresh (org-entry-get day "ID"))
        (+endgame--merge-do-lists day))
      ;; every entry, not only the first: a day whose move was cut short
      ;; gets its staged items (last night's Sleep) at its next entry
      (when (and day (not +endgame--no-staging) (org-entry-get day "ID"))
        ;; the upcoming note (and the sleep source's :SKIP:) are saved (the
        ;; day is the buffer being written in): until then vault-api would
        ;; see the items in both places
        (let ((n (+endgame-stage-into-day day)))
          (when fresh
            (+endgame--sleep-ensure-night (+endgame--date (org-with-point-at day (+journal--day-time)))))
          (dolist (b (funcall others))
            (unless (memq b dirty)
              (with-current-buffer b (when (buffer-modified-p) (save-buffer)))))
          (when (> n 0)
            (message "Moved %d item%s from upcoming into the day" n (if (= n 1) "" "s"))))))))

(advice-add '+org-journal-init-day :around #'+endgame--init-day-a)

;;; Days

(defun +endgame--day-marker (date)
  "Marker at the journal day heading of DATE (\"YYYY-MM-DD\"), or nil."
  (require 'org-journal)
  (let ((file (org-journal--get-entry-path (+endgame--date-time date))))
    (when (or (find-buffer-visiting file) (file-exists-p file)) ; a new week isn't saved yet
      (with-current-buffer (+endgame--buffer file)
        (org-with-wide-buffer
         (goto-char (point-min))
         (when (re-search-forward (format "^\\*[ \t]+.*%s" (regexp-quote date)) nil t)
           (copy-marker (line-beginning-position))))))))

(defun +endgame--create-day (time &optional ask)
  "Make TIME's day exist and set it up; return a marker at its heading.
The same path as making a day by hand: `org-journal-new-entry' writes the
week file header, the day heading and the carryover, then
`+org-journal-init-day' adds the ID, :daily:, the clocktable, the DO list
(and, through `+endgame--init-day-a', the staging
move and the night's Sleep copy). Without ASK the last-night and morning
prompts are answered no. Only
org's today carries open TODOs over, so making a future day never takes
today's. A day heading that exists without an ID is set up in place."
  (require 'org-journal)
  (let ((date (+endgame--date time)))
    (save-current-buffer
      (save-window-excursion
        (let ((org-journal-find-file-fn (lambda (f) (set-buffer (+endgame--buffer f))))
              (org-journal-hide-entries-p nil)
              (org-journal-carryover-items
               (if (equal date (+endgame--today)) org-journal-carryover-items "")))
          ;; a new week file's header ends with a week clocktable that
          ;; org-journal updates on the spot: a :scope agenda pass over
          ;; every agenda file (seconds, more on a cold daemon) for a week
          ;; with nothing clocked yet. It fills in at its first update.
          (cl-letf (((symbol-function 'org-ctrl-c-ctrl-c) #'ignore))
            (org-journal-new-entry t time)))))
    (let ((day (or (+endgame--day-marker date)
                   (error "org-journal made no heading for %s" date))))
      (with-current-buffer (marker-buffer day)
        (org-with-wide-buffer
         (goto-char day)
         (if ask
             (+org-journal-init-day)
           (cl-letf (((symbol-function 'y-or-n-p) #'ignore))
             (+org-journal-init-day)))))
      day)))

(defun +endgame--ensure-day (date &optional ask)
  "Marker at DATE's day heading, made and set up first when it isn't yet."
  (let ((day (+endgame--day-marker date)))
    (if (and day (org-entry-get day "ID"))
        day
      (+endgame--create-day (+endgame--date-time date) ask))))

(defun +endgame-day-ensure (&optional date sleep morning)
  "Make DATE's day exist, then move its staged items into it. JSON.
DATE is \"YYYY-MM-DD\", nil for org's today. Creates the day heading in
its weekly file when missing (ID, :daily:, clocktable, DO list,
carryover for today), asking nothing, then moves DATE's items from
the upcoming note into the DO list. Safe to call again. Saves what it
changes. Returns {\"date\",\"file\",\"created\",\"moved\",\"files\"}:
file is the week file (absolute), files every file it saved, relative
to the vault.

SLEEP and MORNING are the answers to the two questions making a day by
hand asks (\"Log last night?\", \"Log morning?\"), for a client that
asked them itself. Both go on last night's Sleep heading (the night of
the day before DATE), made when missing: SLEEP is (BED WAKE), a closed
CLOCK line (`+sleep-log-night'), MORNING is (HEADACHE FRESHNESS MOOD
NOTES) (`+sleep-put-morning'). Nil leaves that log alone. They're
written for an existing day too. A new day gets its own night's Sleep
copy (`+sleep-ensure-night') after the staging move."
  (let ((inhibit-interaction t)
        (date (or date (+endgame--today)))
        (+endgame--saved nil)
        result)
    (+endgame--saving
      (let* ((day (+endgame--day-marker date))
             (fresh (not (and day (org-entry-get day "ID")))))
        (when fresh
          (let ((+endgame--no-staging t))
            (setq day (+endgame--create-day (+endgame--date-time date)))))
        (let ((night (+sleep--add-days date -1)))
          (when sleep (+sleep-log-night night (nth 0 sleep) (nth 1 sleep)))
          (when morning (+sleep-put-morning night morning)))
        (let ((moved (+endgame-stage-into-day day)))
          (when fresh (+endgame--sleep-ensure-night date))
          ;; these even when an earlier, failed call left them unsaved
          (dolist (buf (list (marker-buffer day) (find-buffer-visiting +endgame-upcoming-file)
                             (+endgame--sleep-source-buffer)))
            (when (and buf (buffer-modified-p buf))
              (with-current-buffer buf (save-buffer))))
          (setq result `((date . ,date)
                         (file . ,(buffer-file-name (marker-buffer day)))
                         (created . ,(if fresh t :json-false))
                         (moved . ,moved)))
          (set-marker day nil))))
    (+endgame--json
     (append result `((files . ,(vconcat (mapcar #'+endgame--relative (reverse +endgame--saved)))))))))

;;; Areas

(defvar +endgame--areas-cache nil
  "(KEY . AREAS): the parsed areas note and what it was parsed from.")

(defun +endgame--baseline (value)
  "An H:MM baseline VALUE in minutes, or nil."
  (when (and value (string-match-p "[0-9]" value))
    (round (org-duration-to-minutes (string-trim value)))))

(defun +endgame--parse-areas ()
  "The areas of the areas note in the current buffer, in file order."
  (let (areas)
    (org-map-entries
     (lambda ()
       (let ((tag (org-entry-get nil "AREA_TAG")))
         (when (and tag (= (org-current-level) 2))
           (let ((category (save-excursion
                             (org-up-heading-safe)
                             (replace-regexp-in-string
                              "[ \t]+category\\'" ""
                              (substring-no-properties (org-get-heading t t t t)) t))))
             (push `((name . ,(substring-no-properties (org-get-heading t t t t)))
                     (category . ,category)
                     (tag . ,(string-trim tag))
                     (strategy . ,(org-entry-get nil "STRATEGY"))
                     (baselineWeek . ,(+endgame--baseline (org-entry-get nil "BASELINE_WEEK")))
                     (baselineDay . ,(+endgame--baseline (org-entry-get nil "BASELINE_DAY")))
                     (sources . ,(split-string (or (org-entry-get nil "SOURCES") "") nil t))
                     (template . ,(org-entry-get nil "SESSION_TEMPLATE" t))
                     (sessionStates . ,(split-string (or (org-entry-get nil "SESSION_STATES") "") nil t))
                     (fallback . ,(if (equal (org-entry-get nil "FALLBACK") "yes") t :json-false))
                     (track . ,(if (member (downcase (or (org-entry-get nil "TRACK") "yes")) '("no" "false" "nil" "0")) :json-false t))
                     (id . ,(org-entry-get nil "ID")))
                   areas))))))
    (nreverse areas)))

(defun +endgame-areas ()
  "The areas registry: an alist per level 2 heading with an AREA_TAG.
Keys: name, category, tag, strategy, baselineWeek and baselineDay (minutes
or nil), sources (the SOURCES words), id. Never hardcoded: read from
`+endgame-areas-file' and re-read when it changes."
  (let* ((buf (+endgame--buffer +endgame-areas-file))
         (key (list +endgame-areas-file buf (buffer-modified-tick buf))))
    (if (equal (car +endgame--areas-cache) key)
        (cdr +endgame--areas-cache)
      (let ((areas (with-current-buffer buf (org-with-wide-buffer (+endgame--parse-areas)))))
        (setq +endgame--areas-cache (cons key areas))
        areas))))

(defun +endgame--area (tag)
  "The area whose AREA_TAG is TAG, or nil."
  (seq-find (lambda (a) (equal (alist-get 'tag a) tag)) (+endgame-areas)))

(defun +endgame--files-with-filetag (tag)
  "Vault files whose #+filetags has TAG (archives, templates and config left out)."
  (seq-remove (lambda (f) (string-match-p "/archive/" f))
              (+endgame--rg-files (format "^#\\+(?i:filetags):.*:%s:" (regexp-quote tag))
                                  (list +endgame-vault-dir))))

(defun +endgame--prop-sources (key)
  "(FILE . ID) of every journal heading with property KEY and an :ID:."
  (let ((re (format "^[ \t]*:%s:[ \t]" (regexp-quote key)))
        out)
    (dolist (file (+endgame--rg-files (format "^\\s*:%s:\\s" (regexp-quote key))
                                      (list (expand-file-name org-journal-dir))))
      (with-current-buffer (org-get-agenda-file-buffer file)
        (org-with-wide-buffer
         (goto-char (point-min))
         (while (re-search-forward re nil t)
           (save-excursion
             (when (ignore-errors (org-back-to-heading t) t)
               (when-let* ((id (and (org-entry-get nil key) (org-entry-get nil "ID"))))
                 (push (cons file id) out))))))))
    (nreverse out)))

(defconst +endgame-node-type-tags
  '("system" "project" "atomic" "concept" "material" "component" "sub" "tmn" "index" "structure" "topic")
  "Filetags that say what kind of note it is, not what it is about.
A topic tag (cs, piano) is narrower than any of these. shortcut: a fixed
list, mirrored by NODE_TYPE_TAGS in vault-MCP core/areas.ts; add a new
node type in both.")

(defun +endgame--tag-rank (tag)
  "How wide filetag TAG is as a claim, (NODE-TYPE-P . FILES): smaller is narrower."
  (cons (if (member tag +endgame-node-type-tags) 1 0)
        (length (+endgame--files-with-filetag tag))))

(defun +endgame--files-of-others (area tag)
  "Files with filetag TAG that an area other than AREA owns instead.
One file, one owner, the narrowest source wins (same ladder as the
calendar in vault-MCP): a file: source beats any tag, of two tags a topic
tag beats a node-type tag, then the one on fewer files, then the area
listed first."
  (let ((mine (+endgame--tag-rank tag))
        (me (alist-get 'tag area))
        (before t)
        out)
    (dolist (other (+endgame-areas))
      (if (equal (alist-get 'tag other) me)
          (setq before nil)
        (dolist (src (alist-get 'sources other))
          (cond
           ((string-prefix-p "file:" src)
            (push (expand-file-name (substring src 5) +endgame-vault-dir) out))
           ((string-prefix-p "tag:" src)
            (let ((theirs (+endgame--tag-rank (substring src 4))))
              (when (or (< (car theirs) (car mine))
                        (and (= (car theirs) (car mine))
                             (or (< (cdr theirs) (cdr mine))
                                 (and (= (cdr theirs) (cdr mine)) before))))
                (setq out (append (+endgame--files-with-filetag (substring src 4)) out)))))))))
    out))

(defun +endgame-area-sources (area)
  "Where AREA's clocked time comes from: a list of (FILE . ID).
ID is nil for a whole file. AREA is an area alist or its tag. From the
SOURCES words: tag:X is every file with filetag X that no other area
owns by a narrower source (`+endgame--files-of-others'), file:P the file
at P from the vault, id:U the subtree of that heading, prop:KEY every
heading in the journal that has property KEY (each by its :ID:; the Sleep
headings with prop:SLEEP_ID)."
  (let ((area (if (stringp area) (+endgame--area area) area)))
    (delete-dups
     (cl-loop
      for src in (alist-get 'sources area)
      append (cond
              ((string-prefix-p "tag:" src)
               (let ((tag (substring src 4)))
                 (mapcar #'list (seq-difference (+endgame--files-with-filetag tag)
                                                (+endgame--files-of-others area tag)))))
              ((string-prefix-p "file:" src)
               (let ((f (expand-file-name (substring src 5) +endgame-vault-dir)))
                 (and (file-exists-p f) (list (list f)))))
              ((string-prefix-p "prop:" src)
               (+endgame--prop-sources (substring src 5)))
              ((string-prefix-p "id:" src)
               (let* ((id (substring src 3))
                      (f (org-id-find-id-file id)))
                 (and f (list (cons f id))))))))))

(defun +endgame--area-tables (sources params)
  "Clocktable data (`org-clock-get-table-data') for each of SOURCES with PARAMS."
  (cl-loop
   for (file . id) in sources
   for table = (with-current-buffer (org-get-agenda-file-buffer file)
                 (org-with-wide-buffer
                  (when (or (not id)
                            (when-let* ((pos (org-find-entry-with-id id)))
                              (goto-char pos)
                              (org-narrow-to-subtree)
                              t))
                    (org-clock-get-table-data file params))))
   when table collect table))

(defun +endgame--range (from to)
  "Clock range strings (TSTART TEND) of the days FROM..TO, as day clocktables count them."
  (list (car (org-clock-special-range from nil t))
        (nth 1 (org-clock-special-range to nil t))))

(defun +endgame-area-clocked (area from &optional to)
  "Minutes clocked in AREA's sources on the days FROM..TO (\"YYYY-MM-DD\").
AREA is an area alist or its tag. Nil when the area has no sources."
  (when-let* ((sources (+endgame-area-sources area)))
    (pcase-let ((`(,ts ,te) (+endgame--range from (or to from))))
      (apply #'+ (mapcar #'cadr (+endgame--area-tables
                                 sources (list :tstart ts :tend te :maxlevel 1)))))))

;;; Moving a day item to another day

;; A session is dated by its own plain timestamp (a lesson by its
;; SCHEDULED), and a session
;; copy also by the day heading it sits under. Giving one a SCHEDULED for
;; another day leaves it where it was: today's list and the calendar still
;; show it today. `+endgame-move-to-day' moves the date itself, and the
;; heading with it. A copy with no date of its own gets a plain timestamp.

(defun +endgame-day-item-p (&optional pom)
  "Non-nil when the entry at POM is dated by its own timestamp, not SCHEDULED:
a session, or any entry with a plain active timestamp in a daily note or the
upcoming note. Not a night's Sleep copy: `+sleep-plan' retimes those."
  (org-with-point-at (or pom (point))
    (org-back-to-heading t)
    ;; a night's Sleep copy is dated by its :NIGHT:: `+sleep-plan' moves it
    (and (not (org-entry-get nil "SLEEP_ID"))
         (or (+endgame-session-p)
             (and (+endgame-entry-stamp)
                  (buffer-file-name)
                  (or (file-in-directory-p (buffer-file-name) org-journal-dir)
                      (file-equal-p (buffer-file-name) +endgame-upcoming-file)))))))

(defun +endgame--moved-stamp (stamp date &optional time end)
  "STAMP moved to DATE (\"YYYY-MM-DD\"), keeping its time and range.
TIME (\"HH:MM\") and END replace them when given."
  (pcase-let* ((`(,_ ,start ,old-end ,_) (+endgame--stamp-range stamp))
               (start (or time start))
               (end (if time end old-end)))
    (+endgame--format-stamp
     (if start
         (pcase-let ((`(,h ,m) (mapcar #'string-to-number (split-string start ":")))
                     (`(,y ,mo ,d) (mapcar #'string-to-number (split-string date "-"))))
           (encode-time 0 m h d mo y))
       (+endgame--date-time date))
     (and start t) end)))

(defun +endgame--redate-entry (date &optional time end)
  "Put the entry at point on DATE: its plain timestamp, else its SCHEDULED.
A plain timestamp is the entry's date, so a SCHEDULED next to it goes.
An entry with neither gets a plain
timestamp after its drawers, where a session keeps it."
  (org-back-to-heading t)
  (let ((stamp (+endgame-entry-stamp))
        (sched (org-entry-get nil "SCHEDULED"))
        (bound (save-excursion (outline-next-heading) (point))))
    (cond
     (stamp
      (save-excursion
        ;; no reschedule note: this is the stray one the old path left
        (when sched
          (org-remove-timestamp-with-keyword org-scheduled-string))
        ;; the new stamp first: computing it clobbers the match data
        (let ((new (+endgame--moved-stamp stamp date time end)))
          (re-search-forward (regexp-quote stamp) (save-excursion (outline-next-heading) (point)))
          (replace-match new t t))))
     (sched
      (save-excursion
        (let ((new (+endgame--moved-stamp sched date time end)))
          (re-search-forward (concat "SCHEDULED: " (regexp-quote sched)) bound)
          (replace-match (concat "SCHEDULED: " new) t t))))
     (t
      (let ((new (+endgame--moved-stamp
                  (+endgame--format-stamp (+endgame--date-time date)) date time end)))
        (save-excursion
          (org-end-of-meta-data t)
          (unless (bolp) (insert "\n"))
          (insert new "\n")))))))

(defun +endgame--find-id (buffer id)
  "Marker at the heading with :ID: ID in BUFFER, or nil."
  (with-current-buffer buffer
    (org-with-wide-buffer
     (goto-char (point-min))
     (when (re-search-forward (format "^[ \t]*:ID:[ \t]+%s[ \t]*$" (regexp-quote id)) nil t)
       (org-back-to-heading t)
       (point-marker)))))

(defun +endgame-move-to-day (pom date &optional time end)
  "Move the day item at POM to DATE (\"YYYY-MM-DD\"); return a marker at it.
Its timestamp goes to DATE, keeping the time unless TIME (\"HH:MM\",
END for a range) is given. A copy in a daily note or the upcoming note
goes with it: into DATE's DO list, or into upcoming when DATE has no
daily note yet (making that day moves it in). An appointment stays where
it is. Asks nothing; the caller saves."
  (let* ((m (org-with-point-at pom   ; the subtree is cut from here: its heading
              (org-back-to-heading t)
              (point-marker)))
         (id (org-with-point-at m (org-id-get-create)))
         (file (buffer-file-name (marker-buffer m)))
         (in-journal (and file (file-in-directory-p file org-journal-dir)))
         (in-upcoming (and file (file-equal-p file +endgame-upcoming-file))))
    (org-with-point-at m
      (org-with-wide-buffer
       (+endgame--redate-entry date time end)))
    (if (not (or in-journal in-upcoming))
        m
      (let* ((target (+endgame--day-marker date))
             (here (with-current-buffer (marker-buffer m)
                     (org-with-wide-buffer
                      (goto-char m)
                      (save-excursion
                        (while (and (org-current-level) (> (org-current-level) 1))
                          (org-up-heading-safe))
                        (point)))))
             (same (and in-journal target
                        (eq (marker-buffer target) (marker-buffer m))
                        (= here target))))
        (if (or same (and in-upcoming (not target)))
            m
          (let (text)
            (with-current-buffer (marker-buffer m)
              (org-with-wide-buffer
               (goto-char m)
               (let ((beg (point))
                     (stop (save-excursion (org-end-of-subtree t t) (point))))
                 (setq text (buffer-substring-no-properties beg stop))
                 (delete-region beg stop)
                 ;; the DO list it came from recounts
                 (when (and in-journal (org-up-heading-safe))
                   (org-update-statistics-cookies nil)))))
            (set-marker m nil)
            (if target
                (+endgame--append-to-do-list target (list text))
              (+endgame--append-to-upcoming text))
            (or (+endgame--find-id (if target (marker-buffer target)
                                     (+endgame--buffer +endgame-upcoming-file))
                                   id)
                (error "Lost %s while moving it" id))))))))

(defun +endgame-move-to-day-json (file line id date &optional time end)
  "`+endgame-move-to-day' for the server: asks nothing, saves, returns JSON.
The item is the heading with :ID: ID in FILE, or (ID nil) the heading on
LINE (1-based). Refuses an entry that isn't a day item. Returns
{\"file\", \"line\", \"id\", \"where\": \"day\"|\"upcoming\"|\"same\", \"files\"}."
  (let ((inhibit-interaction t)
        (+endgame--saved nil)
        result)
    (+endgame--saving
      (let* ((buf (+endgame--buffer file))
             (m (or (and id (+endgame--find-id buf id))
                    (with-current-buffer buf
                      (org-with-wide-buffer
                       (goto-char (point-min))
                       (forward-line (1- line))
                       (unless (org-at-heading-p) (error "No heading on line %d of %s" line file))
                       (point-marker))))))
        (unless (+endgame-day-item-p m)
          (error "%s isn't a session" (org-with-point-at m (+endgame--title))))
        (let* ((to (+endgame-move-to-day m date time end))
               (to-file (buffer-file-name (marker-buffer to))))
          (setq result
                `((file . ,to-file)
                  (line . ,(with-current-buffer (marker-buffer to)
                             (org-with-wide-buffer (line-number-at-pos to))))
                  (id . ,(org-entry-get to "ID"))
                  (where . ,(cond ((file-equal-p to-file +endgame-upcoming-file) "upcoming")
                                  ((file-in-directory-p to-file org-journal-dir) "day")
                                  (t "same"))))))))
    (+endgame--json
     (append result `((files . ,(vconcat (mapcar #'+endgame--relative (reverse +endgame--saved)))))))))

;;; Skipped occurrences

(defun +endgame-skip-json (file line id date)
  "Skip DATE (\"YYYY-MM-DD\") of a repeating heading: add it to its :SKIP:.
The heading has :ID: ID in FILE, or (ID nil) is on LINE (1-based).
Saves; returns JSON {\"skip\": [dates], \"files\"}."
  (let ((inhibit-interaction t)
        (+endgame--saved nil)
        dates)
    (+endgame--saving
      (let* ((buf (+endgame--buffer file))
             (m (or (and id (+endgame--find-id buf id))
                    (with-current-buffer buf
                      (org-with-wide-buffer
                       (goto-char (point-min))
                       (forward-line (1- line))
                       (unless (org-at-heading-p) (error "No heading on line %d of %s" line file))
                       (point-marker))))))
        (org-with-point-at m
          (org-with-wide-buffer
           (+repeat-skip-add date)
           (setq dates (+repeat-skip-dates))))))
    (+endgame--json `((skip . ,(vconcat dates))
                      (files . ,(vconcat (mapcar #'+endgame--relative (reverse +endgame--saved))))))))

;;; Sessions: SPC j s

(defun +endgame-session-states ()
  "The keywords a session may carry besides none: the SESSION_STATES of the
areas (a lesson is NOPLAN, PLANNED or NOTPAID). A heading in one of these
is a session, not a task."
  (delete-dups (apply #'append (mapcar (lambda (a) (copy-sequence (alist-get 'sessionStates a)))
                                       (+endgame-areas)))))

(defun +endgame-session-p (&optional pom)
  "Non-nil when the entry at POM is a session: a timed stamp (a plain one, or
SCHEDULED for a lesson) and no keyword, or one of `+endgame-session-states'.
A night's Sleep copy isn't: `+sleep-plan' owns those."
  (org-with-point-at (or pom (point))
    (org-back-to-heading t)
    (and (not (org-entry-get nil "SLEEP_ID"))
         (let ((state (org-get-todo-state)))
           (or (null state) (member state (+endgame-session-states))))
         (let ((stamp (or (+endgame-entry-stamp) (org-entry-get nil "SCHEDULED"))))
           (and stamp (+endgame--timed-p stamp) t)))))

(defun +endgame-session-area (&optional pom)
  "The area tag of the session at POM, or nil when it isn't a session.
Its area is its own :AREA:, or a local tag that is an area's AREA_TAG."
  (org-with-point-at (or pom (point))
    (when (+endgame-session-p)
      (or (org-entry-get nil "AREA")
          (let ((tags (mapcar (lambda (a) (alist-get 'tag a)) (+endgame-areas))))
            (seq-find (lambda (tg) (member tg tags)) (org-get-tags nil t)))))))

(defun +endgame-session-add (tag stamp &optional ask template)
  "Add a session for area TAG at STAMP (an active timestamp, or what org's
date prompt reads, like \"mon 14:00-17:00\"), optionally from TEMPLATE.
Returns where it went: `day' (that day's DO list) or `upcoming' (a day
with no note yet). See `+endgame--place-day-item' for ASK."
  (unless (+endgame--area tag) (user-error "No area with AREA_TAG %s" tag))
  (let* ((stamp (if (string-match-p (concat "\\`" org-tsr-regexp "\\'") stamp)
                    stamp
                  (+endgame--stamp stamp)))
         (date (car (+endgame--stamp-range stamp))))
    (+endgame--place-day-item (+endgame--session-text tag stamp nil template) date ask)))

(defun +endgame--read-area ()
  "Pick an area from the areas note; returns its tag."
  (let* ((cands (mapcar (lambda (a)
                          (cons (format "%s (%s)" (alist-get 'name a) (alist-get 'tag a))
                                (alist-get 'tag a)))
                        (+endgame-areas)))
         (pick (completing-read "Area: " cands nil t)))
    (cdr (assoc pick cands))))

(defun +endgame/session (tag stamp &optional template)
  "Plan a session: pick an area, a time range (\"14:00-17:00\", \"mon 2pm+3:00\")
and a template (the area's default is offered). It goes into that day's DO
list, or into the upcoming note for a future day that has no note yet (the
day's creation moves it in)."
  (interactive
   (let* ((tag (+endgame--read-area))
          (stamp (+endgame--read-stamp "Session (14:00-17:00, mon 2pm+3:00): " nil t)))
     (list tag stamp (+endgame--read-template tag))))
  (+endgame--saving
    (message "%s session %s %s" tag stamp
             (if (eq (+endgame-session-add tag stamp t template) 'upcoming)
                 "staged in upcoming"
               "added to its day"))))

(defun +endgame-sessions (from &optional to)
  "Sessions on the days FROM..TO (\"YYYY-MM-DD\"), in the journal and upcoming.
A list of alists: area, date, start, end, minutes, state, title, file,
line. Killed sessions are left out."
  (let ((to (or to from))
        sessions)
    (dolist (file (delete-dups
                   (append
                    (+endgame--rg-files
                     "<[0-9]{4}-[0-9]{2}-[0-9]{2} [^>]* [0-9]{1,2}:[0-9]{2}"
                     (list (expand-file-name org-journal-dir) +endgame-upcoming-file))
                    ;; rg reads the disk: add what's only in a buffer so far
                    (cl-loop for buf in (buffer-list)
                             for f = (buffer-file-name buf)
                             when (and f (buffer-modified-p buf)
                                       (or (file-equal-p f +endgame-upcoming-file)
                                           (file-in-directory-p f org-journal-dir)))
                             collect f))))
      (with-current-buffer (org-get-agenda-file-buffer file)
        (org-with-wide-buffer
         (goto-char (point-min))
         (while (re-search-forward org-heading-regexp nil t)
           (let ((area (and (not (equal (org-get-todo-state) "KILL"))
                            (+endgame-session-area)))
                 (range (+endgame-entry-time-range)))
             (when (and area range
                        (not (string< (car range) from))
                        (not (string> (car range) to)))
               (push `((area . ,area)
                       (date . ,(nth 0 range))
                       (start . ,(nth 1 range))
                       (end . ,(nth 2 range))
                       (minutes . ,(nth 3 range))
                       (state . ,(and (org-get-todo-state) (substring-no-properties (org-get-todo-state))))
                       (title . ,(+endgame--title))
                       (file . ,file)
                       (line . ,(line-number-at-pos (line-beginning-position) t)))
                     sessions)))))))
    (nreverse sessions)))

(defun +endgame--days (from to)
  "The days FROM..TO (\"YYYY-MM-DD\"), as a list of such strings."
  (let ((a (org-time-string-to-absolute from))
        (b (org-time-string-to-absolute to))
        days)
    (while (<= a b)
      (let ((d (calendar-gregorian-from-absolute a)))
        (push (format "%04d-%02d-%02d" (nth 2 d) (nth 0 d) (nth 1 d)) days))
      (setq a (1+ a)))
    (nreverse days)))

(defun +endgame--hhmm-minutes (hhmm)
  "Minutes after midnight of the \"HH:MM\" HHMM."
  (+ (* 60 (string-to-number (substring hhmm 0 2))) (string-to-number (substring hhmm 3 5))))

(defun +endgame-area-timed (area from &optional to)
  "Timed entries in AREA's sources on the days FROM..TO: (DATE START MINUTES).
An entry counts when its plain active timestamp or its SCHEDULED has a
time range on one of those days (a lesson, SCHEDULED: <2026-11-05 Thu
16:00-17:00>); killed ones don't, see `+endgame--timed-range'.
AREA is an area alist or its tag."
  (let* ((days (+endgame--days from (or to from)))
         (re (concat "<" (regexp-opt days t)))
         out)
    (pcase-dolist (`(,file . ,id) (+endgame-area-sources area))
      (with-current-buffer (org-get-agenda-file-buffer file)
        (org-with-wide-buffer
         (when (or (not id)
                   (when-let* ((pos (org-find-entry-with-id id)))
                     (goto-char pos)
                     (org-narrow-to-subtree)
                     t))
           (goto-char (point-min))
           (let (seen)
             (while (re-search-forward re nil t)
               (save-excursion
                 (when (ignore-errors (org-back-to-heading t) t)
                   (unless (memq (point) seen)
                     (push (point) seen)
                     (pcase (+endgame--timed-range days)
                       (`(,date ,start ,_ ,minutes)
                        (unless (equal (org-get-todo-state) "KILL")
                          (push (list date start minutes) out)))))))))))))
    (nreverse out)))

(defun +endgame--timed-range (days)
  "(DATE START END MINUTES) of the entry at point when it has a time range on DAYS.
Its plain active timestamp, else its SCHEDULED (a lesson's
SCHEDULED: <… 16:00-17:00>). DEADLINE doesn't count."
  (seq-find (lambda (r) (and r (nth 3 r) (> (nth 3 r) 0) (member (car r) days)))
            (list (+endgame-entry-time-range)
                  (when-let* ((sch (org-entry-get nil "SCHEDULED")))
                    (+endgame--stamp-range sch)))))

(defun +endgame--union-minutes (spans)
  "Minutes covered by SPANS, a list of (DATE START MINUTES); overlaps count once."
  (let ((total 0))
    (dolist (day (seq-group-by #'car spans))
      (let ((cur-start nil) (cur-end nil))
        (dolist (s (sort (mapcar (lambda (s)
                                   (let ((b (+endgame--hhmm-minutes (nth 1 s))))
                                     (cons b (+ b (nth 2 s)))))
                                 (cdr day))
                         (lambda (x y) (< (car x) (car y)))))
          (if (and cur-end (<= (car s) cur-end))
              (setq cur-end (max cur-end (cdr s)))
            (when cur-end (setq total (+ total (- cur-end cur-start))))
            (setq cur-start (car s) cur-end (cdr s))))
        (when cur-end (setq total (+ total (- cur-end cur-start))))))
    total))

(defun +endgame-area-planned (area from &optional to sessions)
  "Minutes planned for AREA on the days FROM..TO. AREA is an alist or a tag.
Its sessions, and every timed entry in its SOURCES (`+endgame-area-timed':
the lessons of tutoring), counted once where they overlap. SESSIONS,
when given, is a `+endgame-sessions' list to count from."
  (let* ((to (or to from))
         (area (if (stringp area) (or (+endgame--area area) `((tag . ,area))) area))
         (tag (alist-get 'tag area))
         (mine (seq-filter (lambda (s) (and (equal (alist-get 'area s) tag)
                                            (alist-get 'start s) (alist-get 'minutes s)))
                           (or sessions (+endgame-sessions from to)))))
    (+endgame--union-minutes
     (append (mapcar (lambda (s) (list (alist-get 'date s) (alist-get 'start s) (alist-get 'minutes s)))
                     mine)
             (+endgame-area-timed area from to)))))

(defun +endgame--area-tracked-p (area)
  "Non-nil unless AREA says TRACK: no, which keeps it out of the time report."
  (not (eq :json-false (alist-get 'track area))))

(defun +endgame-areas-report (from &optional to)
  "Planned vs clocked per area for the days FROM..TO: a list of alists.
Keys: tag, name, category, planned and clocked (minutes; clocked is nil
for an area with no SOURCES), baselineWeek, baselineDay. An area with
TRACK: no isn't in it."
  (let* ((to (or to from))
         (sessions (+endgame-sessions from to)))
    (mapcar (lambda (a)
              `((tag . ,(alist-get 'tag a))
                (name . ,(alist-get 'name a))
                (category . ,(alist-get 'category a))
                (planned . ,(+endgame-area-planned a from to sessions))
                (clocked . ,(+endgame-area-clocked a from to))
                (baselineWeek . ,(alist-get 'baselineWeek a))
                (baselineDay . ,(alist-get 'baselineDay a))))
            (seq-filter #'+endgame--area-tracked-p (+endgame-areas)))))

(defun +endgame-areas-json ()
  "The areas registry as JSON: `+endgame-areas', plus each area's source files."
  (let ((inhibit-interaction t))
    (+endgame--json
     (vconcat
      (mapcar (lambda (a)
                (append (seq-remove (lambda (kv) (eq (car kv) 'sources)) a)
                        `((sources . ,(vconcat (alist-get 'sources a)))
                          (files . ,(vconcat (delete-dups (mapcar #'car (+endgame-area-sources a))))))))
              (+endgame-areas))))))

(defun +endgame-areas-report-json (from &optional to)
  "`+endgame-areas-report' for FROM..TO (\"YYYY-MM-DD\", nil = org's today) as JSON."
  (let* ((inhibit-interaction t)
         (from (or from (+endgame--today))))
    (+endgame--json `((from . ,from) (to . ,(or to from))
                      (areas . ,(vconcat (+endgame-areas-report from to)))))))

;;; Clocktable per area: #+BEGIN: endgame-areas

(defun +endgame--params-days (params)
  "The days (FROM TO) a clocktable's PARAMS cover, or nil for all time."
  (let* ((block (plist-get params :block))
         (range (if block
                    (org-clock-special-range block nil nil
                                             (plist-get params :wstart) (plist-get params :mstart))
                  (let ((ts (plist-get params :tstart)) (te (plist-get params :tend)))
                    (and ts te (list (org-time-string-to-time ts) (org-time-string-to-time te)))))))
    (when range
      ;; a :block day runs from `org-extend-today-until' to the same hour of
      ;; the next day; the end is exclusive, so the last second before it
      (let ((shift (if block (* 3600 org-extend-today-until) 0)))
        (list (+endgame--date (time-subtract (car range) shift))
              (+endgame--date (time-subtract (nth 1 range) (1+ shift))))))))

(defun org-dblock-write:endgame-areas (params)
  "A clocktable per area of the areas note, from each area's SOURCES.
Takes a clocktable's parameters (:block or :tstart/:tend, :maxlevel,
:fileskip0, …). Each table's caption has the area's planned session time
and its baseline. :skip0 leaves out areas with nothing clocked; areas
without SOURCES are left out."
  (let* ((params (org-combine-plists org-clocktable-defaults '(:maxlevel 2 :fileskip0 t) params))
         (days (+endgame--params-days params))
         (sessions (and days (+endgame-sessions (nth 0 days) (nth 1 days))))
         (block (plist-get params :block))
         (range (if block
                    (org-clock-special-range block nil t (plist-get params :wstart) (plist-get params :mstart))
                  (list (plist-get params :tstart) (plist-get params :tend))))
         (params (org-combine-plists params (list :block nil :tstart (car range) :tend (nth 1 range))))
         out)
    (dolist (area (seq-filter #'+endgame--area-tracked-p (+endgame-areas)))
      (when-let* ((sources (+endgame-area-sources area)))
        (let* ((tables (+endgame--area-tables sources params))
               (total (apply #'+ (mapcar #'cadr tables)))
               (week (alist-get 'baselineWeek area))
               (daily (alist-get 'baselineDay area))
               (header (concat "#+CAPTION: " (alist-get 'name area)
                               " :" (alist-get 'tag area) ":"
                               (if days (format " — planned %s, clocked %s"
                                                (org-duration-from-minutes
                                                 (+endgame-area-planned area (nth 0 days) (nth 1 days) sessions))
                                                (org-duration-from-minutes total))
                                 "")
                               (if week (format ", baseline %s/week" (org-duration-from-minutes week)) "")
                               (if daily (format ", %s/day" (org-duration-from-minutes daily)) "")
                               (if block (format " (%s)" block) "")
                               "\n")))
          (unless (and (plist-get params :skip0) (zerop total))
            ;; each table on its own: the writer aligns in place, which
            ;; would drag a shared insertion point into the table
            (push (with-temp-buffer
                    (let ((org-mode-hook nil)) (org-mode))
                    (org-clocktable-write-default
                     (point) tables
                     (org-combine-plists params (list :multifile t :header header)))
                    (string-trim-right (buffer-substring-no-properties (point-min) (point-max))))
                  out)))))
    (insert (string-join (nreverse out) "\n\n"))))

;;; Keys

(when (fboundp 'map!)
  (map! :leader :prefix "j"
        :desc "Session"        "s" #'+endgame/session
        :desc "Search Forever" "S" #'org-journal-search-forever))

(provide '+endgame-capture)
;;; +endgame-capture.el ends here
