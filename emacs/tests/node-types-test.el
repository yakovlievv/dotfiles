;;; node-types-test.el --- tests for +node-types.el -*- lexical-binding: t; -*-
;;
;; emacs -Q --batch -L ~/.config/emacs/.local/straight/build-31.1/org \
;;   -l ~/.config/doom/tests/node-types-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(defvar +node-types-test--dir (file-name-directory (or load-file-name buffer-file-name)))
(load (expand-file-name "../+node-types.el" +node-types-test--dir) nil t)

(defconst +node-types-test-def "\
* Node types
:PROPERTIES:
:ID: types
:MISC: [[id:misc][Misc tags]]
:VIEWS: [[id:views][Views]]
:END:
** Study notes
*** Atomic
:PROPERTIES:
:TAG: atomic
:ICON: A
:TREES: [[id:domain][Domain]]
:AREA_RANK: narrow
:END:
** System
:PROPERTIES:
:TAG: system
:TREES: [[id:domain][Domain]] [[id:parts][Parts]]
:END:
** Broken
:PROPERTIES:
:TAG: broken
:TREES: [[id:nowhere][x]]
:END:
* Tag trees
** Domain
:PROPERTIES:
:ID: domain
:AREA_RANK: narrow
:END:
*** computer science
:PROPERTIES:
:TAG: cs
:ICON: C
:END:
**** some prose grouping
***** unix
:PROPERTIES:
:TAG: unix
:END:
****** emacs
:PROPERTIES:
:TAG: emacs
:END:
**** web
:PROPERTIES:
:TAG: web
:END:
*** askesis
:PROPERTIES:
:TAG: askesis
:END:
** Parts
:PROPERTIES:
:ID: parts
:END:
*** sub
:PROPERTIES:
:TAG: sub
:END:
*** component
:PROPERTIES:
:TAG: component
:END:
* Misc tags
:PROPERTIES:
:ID: misc
:END:
** ai_gen
:PROPERTIES:
:TAG: ai_gen
:ICON: G
:END:
** dup
:PROPERTIES:
:TAG: web
:END:
* Views
:PROPERTIES:
:ID: views
:END:
** by type
:PROPERTIES:
:LEVELS: Type *
:END:
** by domain
:PROPERTIES:
:LEVELS: [[id:domain][Domain]] Type *
:END:
** broken view
:PROPERTIES:
:LEVELS: [[id:nowhere2][x]] Foo Type
:END:
")

(defmacro +node-types-test--with-def (&rest body)
  (declare (indent 0))
  `(let* ((dir (make-temp-file "nodetypes" t))
          (file (expand-file-name "def.org" dir))
          (org-id-locations-file (expand-file-name "ids" dir))
          (org-id-locations nil)
          (org-id-files nil)
          (org-id-track-globally t)
          (+node-types-id "types")
          (+node-types--cache nil))
     (with-temp-file file (insert +node-types-test-def))
     (org-id-update-id-locations (list file) t)
     ;; org-id remembers files it saw (org-id-files) and scans open org buffers:
     ;; an earlier fixture would answer this test's ids
     (unwind-protect (progn ,@body)
       (when-let* ((b (find-buffer-visiting file))) (kill-buffer b)))))

(ert-deftest +node-types-reads-types-trees-misc ()
  (+node-types-test--with-def
    (let ((d (+node-types)))
      (should (equal (+node-types-type-tags d) '("atomic" "system" "broken")))
      (should (equal (plist-get (cdr (assoc "system" (plist-get d :types))) :trees) '("domain" "parts")))
      (should (equal (+node-types-tag-tree "emacs" d) '("domain" "cs" "unix" "emacs")))
      (should (equal (+node-types-tag-tree "web" d) '("domain" "cs" "web")))
      (should (equal (+node-types-tag-tree "sub" d) '("parts" "sub")))
      (should (equal (plist-get d :misc) '("ai_gen" "web")))
      (should (equal (plist-get d :errors)
                     '("tree nowhere (in :TREES:) not found"
                       "view broken view: tree nowhere2 is in no type's :TREES:"
                       "view broken view: unknown level Foo (a tree link, Type or *)"
                       "tag web is defined more than once")))
      (should (equal (plist-get d :views)
                     '(("by type" type rest) ("by domain" "domain" type rest) ("broken view" "nowhere2" type))))
      (should (+node-types-wide-p "system" d))
      (should-not (+node-types-wide-p "atomic" d))
      (should (+node-types-wide-p "sub" d))
      (should-not (+node-types-wide-p "cs" d))
      (should-not (+node-types-wide-p "nope" d))
      (should (equal (+node-types-org-groups d)
                     '((:startgrouptag) ("cs") (:grouptags) ("unix") ("web") (:endgrouptag)
                       (:startgrouptag) ("unix") (:grouptags) ("emacs") (:endgrouptag))))
      (should (string-match-p "\"path\":\\[\"cs\",\"unix\",\"emacs\"\\]" (+node-types-json)))
      (should (equal (plist-get d :icons) '(("atomic" . "A") ("cs" . "C") ("ai_gen" . "G"))))
      (should (equal (+node-types-icon "cs" d) "C"))
      (should-not (+node-types-icon "web" d))
      (should (eq d (+node-types))))))   ; cached while the file is unchanged

(ert-deftest +node-types-notes-with-tag-follows-the-tree ()
  (+node-types-test--with-def
    (let* ((vault (make-temp-file "vault" t))
           (+node-types--filetags nil)
           (d (+node-types)))
      (dolist (f '(("a.org" . "#+title: a\n#+filetags: :atomic:emacs:\n")
                   ("b.org" . "#+title: b\n#+FILETAGS: :system:web:planned\n") ; no closing colon
                   ("c.org" . "#+title: c\n#+filetags: :askesis:\n")
                   ("archive/d.org" . "#+filetags: :cs:\n")
                   ("templates/e.org" . "#+filetags: :cs:\n")
                   ("f.org" . "* heading :cs:\n")))
        (let ((p (expand-file-name (car f) vault)))
          (make-directory (file-name-directory p) t)
          (with-temp-file p (insert (cdr f)))))
      (should (equal (+node-types-tag-family "cs" d) '("cs" "unix" "emacs" "web")))
      (should (equal (+node-types-tag-family "emacs" d) '("emacs")))
      (should (equal (mapcar #'file-name-nondirectory (+node-types-notes-with-tag "cs" vault d))
                     '("a.org" "b.org")))
      (should (equal (mapcar #'file-name-nondirectory (+node-types-notes-with-tag "unix" vault d))
                     '("a.org")))
      (should (equal (mapcar #'file-name-nondirectory (+node-types-notes-with-tag "planned" vault d))
                     '("b.org")))
      (should-not (+node-types-notes-with-tag "nope" vault d))
      ;; cached: a new file shows only after the cache is cleared (save hook / ttl)
      (with-temp-file (expand-file-name "g.org" vault) (insert "#+filetags: :web:\n"))
      (should (equal (length (+node-types-notes-with-tag "cs" vault d)) 2))
      (+node-types-filetags-clear)
      (should (equal (length (+node-types-notes-with-tag "cs" vault d)) 3))
      (should (string-match-p "\"cs\":\\[\"cs\",\"unix\",\"emacs\",\"web\"\\]" (+node-types-families-json))))))
