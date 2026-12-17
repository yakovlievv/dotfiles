;;; belongs-test.el --- tests for +belongs.el -*- lexical-binding: t; -*-
;;
;; emacs -Q --batch -L ~/.config/emacs/.local/straight/build-31.1/org \
;;   -l ~/.config/doom/tests/belongs-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)
(require 'org)
(load (expand-file-name "../+belongs.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defconst +belongs-test-system "\
:PROPERTIES:
:ID:       file-id
:END:
#+title: homelab
#+filetags: :system:unix:

* backups :component:
:PROPERTIES:
:ID:       backups-id
:END:
** restic config
:PROPERTIES:
:ID:       restic-id
:END:
** plain heading, no id
*** deep node under a plain heading
:PROPERTIES:
:ID:       deep-id
:END:
* TODO a task with an id
:PROPERTIES:
:ID:       task-id
:END:
* already placed
:PROPERTIES:
:ID:       placed-id
:BELONGS:  [[id:elsewhere][somewhere else]]
:END:
* excluded
:PROPERTIES:
:ID:       excluded-id
:ROAM_EXCLUDE: t
:END:
* Sleep
:PROPERTIES:
:ID:       session-id
:END:
<2026-11-10 Tue 00:30-08:00>
* Sleep
:PROPERTIES:
:ID:       past-session-id
:AREA:     sleep
:END:
:LOGBOOK:
CLOCK: [2026-12-09 Wed 01:41]--[2026-12-09 Wed 12:50] => 11:09
:END:
")

(defun +belongs-test--prop (id key)
  (save-excursion
    (goto-char (point-min))
    (re-search-forward (format "^:ID: +%s$" id))
    (org-entry-get nil key)))

(ert-deftest +belongs-fill-writes-the-nearest-parent-node ()
  (with-temp-buffer
    (insert +belongs-test-system)
    (org-mode)
    (should (= (+belongs-fill) 3))
    (should (equal (+belongs-test--prop "backups-id" "BELONGS") "[[id:file-id][homelab]]"))
    (should (equal (+belongs-test--prop "restic-id" "BELONGS") "[[id:backups-id][backups]]"))
    ;; a plain heading in between isn't a node: skip it, take the node above
    (should (equal (+belongs-test--prop "deep-id" "BELONGS") "[[id:backups-id][backups]]"))
    (should-not (+belongs-test--prop "task-id" "BELONGS"))          ; tasks are not nodes
    (should-not (+belongs-test--prop "excluded-id" "BELONGS"))      ; :ROAM_EXCLUDE:
    (should-not (+belongs-test--prop "session-id" "BELONGS"))       ; a session moves to its day: not a part
    (should-not (+belongs-test--prop "past-session-id" "BELONGS"))  ; a past session: only its clock and :AREA: left
    (should (equal (+belongs-test--prop "placed-id" "BELONGS")      ; never overwritten
                   "[[id:elsewhere][somewhere else]]"))
    (should (= (+belongs-fill) 0))))                                ; idempotent

(ert-deftest +belongs-fill-only-in-system-project-concept-notes ()
  (dolist (tags '(":atomic:unix:" ":material:book:" ""))
    (with-temp-buffer
      (insert (replace-regexp-in-string ":system:unix:" tags +belongs-test-system t t))
      (org-mode)
      (should (= (+belongs-fill) 0))))
  (dolist (tags '(":project:active:" ":concept:networks:" ":system:sub:"))
    (with-temp-buffer
      (insert (replace-regexp-in-string ":system:unix:" tags +belongs-test-system t t))
      (org-mode)
      (should (= (+belongs-fill) 3)))))

(ert-deftest +belongs-new-node-asks-only-from-a-concept ()
  (let ((concept (generate-new-buffer "concept"))
        (other (generate-new-buffer "atomic"))
        asked)
    (unwind-protect
        (progn
          (with-current-buffer concept
            (insert ":PROPERTIES:\n:ID:       http-id\n:END:\n#+title: HTTP\n#+filetags: :concept:networks:\n\nsee \n")
            (org-mode))
          (with-current-buffer other
            (insert ":PROPERTIES:\n:ID:       x-id\n:END:\n#+title: x\n#+filetags: :atomic:\n\n")
            (org-mode))
          (cl-flet ((new-node (origin finalize answer)
                      (with-temp-buffer
                        (insert ":PROPERTIES:\n:ID:       new-id\n:END:\n#+title: HTTP cookies\n")
                        (org-mode)
                        (goto-char (point-min))
                        (setq asked nil)
                        (cl-letf (((symbol-function 'org-capture-get)
                                   (lambda (key) (and (eq key :finalize) finalize)))
                                  ((symbol-function 'org-roam-capture--get)
                                   (lambda (key) (pcase key
                                                   (:call-location (with-current-buffer origin (point-max-marker))))))
                                  ((symbol-function 'y-or-n-p)
                                   (lambda (prompt) (setq asked prompt) answer)))
                          (+belongs-new-node-h))
                        (goto-char (point-min))
                        (org-entry-get nil "BELONGS"))))
            (should (equal (new-node concept 'insert-link t) "[[id:http-id][HTTP]]"))
            (should (equal asked "Part of HTTP? "))
            (should-not (new-node concept 'insert-link nil))   ; answered no
            (should-not (new-node other 'insert-link t))       ; not from a concept: no question
            (should-not asked)
            (should-not (new-node concept nil t))              ; a plain capture, not a node insert
            (should-not asked)))
      (kill-buffer concept)
      (kill-buffer other))))

(ert-deftest +belongs-fill-days-belong-to-their-week ()
  (with-temp-buffer
    (insert ":PROPERTIES:\n:ID:       week-id\n:END:\n#+title: Week 50 2026\n#+filetags: :journal:weekly:\n\n"
            "* Tuesday, 2026-12-08 :daily:\n:PROPERTIES:\n:ID:       tue-id\n:END:\n** DO list [0/0]\n"
            "** Sleep\n:PROPERTIES:\n:ID:       sleep-id\n:AREA:     sleep\n:END:\n")
    (org-mode)
    (should (= (+belongs-fill) 1))
    (should (equal (+belongs-test--prop "tue-id" "BELONGS") "[[id:week-id][Week 50 2026]]"))
    (should-not (+belongs-test--prop "sleep-id" "BELONGS")))
  (with-temp-buffer                     ; a standalone daily note has no parent to name
    (insert ":PROPERTIES:\n:ID:       day-id\n:END:\n#+title: 2025-12-22\n#+filetags: :journal:daily:\n\n* Recap\n:PROPERTIES:\n:ID:       recap-id\n:END:\n")
    (org-mode)
    (should (= (+belongs-fill) 0))))

(defvar org-roam-directory)

(ert-deftest +belongs-save-hook-reaches-the-journal-not-the-archive ()
  (let* ((org-roam-directory (file-name-as-directory (make-temp-file "vault" t)))
         (else (make-temp-file "elsewhere" t)))
    (unwind-protect
        (dolist (case `((,(expand-file-name "daily/week50-2026-12-07.org" org-roam-directory) . t)
                        (,(expand-file-name "archive/arch_x.org" org-roam-directory) . nil)
                        (,(expand-file-name "x.org" else) . nil)))
          (let ((buffer-file-name (car case)))
            (should (eq (and (+belongs--vault-file-p) t) (cdr case)))))
      (delete-directory org-roam-directory t)
      (delete-directory else t))))
