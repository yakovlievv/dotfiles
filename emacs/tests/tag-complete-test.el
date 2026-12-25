;;; tag-complete-test.el --- tests for +tag-complete.el -*- lexical-binding: t; -*-
;;
;; emacs -Q --batch -L ~/.config/emacs/.local/straight/build-31.1/org \
;;   -l ~/.config/doom/tests/tag-complete-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(load (expand-file-name "../+tag-complete.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defun +tag-complete-test--at (text)
  "(PREFIX . OTHERS) at the | in TEXT, or nil."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (search-forward "|")
    (delete-char -1)
    (pcase (+tag-complete--bounds)
      (`(,beg ,_ ,others) (cons (buffer-substring beg (point)) others)))))

(ert-deftest +tag-complete-where ()
  (should (equal (+tag-complete-test--at "* heading :|") '("")))
  (should (equal (+tag-complete-test--at "** TODO heading :em|") '("em")))
  (should (equal (+tag-complete-test--at "* heading :cs:em|:draft:") '("em" "cs" "draft")))
  (should (equal (+tag-complete-test--at "#+filetags: :em|") '("em")))
  (should (equal (+tag-complete-test--at "#+FILETAGS: :cs:|") '("" "cs")))
  (should-not (+tag-complete-test--at "* note:|"))
  (should-not (+tag-complete-test--at "* heading :em| more words"))
  (should-not (+tag-complete-test--at "body text :em|"))
  (should-not (+tag-complete-test--at "#+title: :em|")))

(ert-deftest +tag-complete-counts ()
  (let* ((org-directory (make-temp-file "tags" t)) (+tag-complete--cache nil))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "a.org" org-directory)
            (insert "#+filetags: :cs:emacs:\n* one :emacs:\n* at 10:30: no tags\nbody :nope:\n:PROPERTIES:\n"))
          (should (equal (+tag-complete-tags) '(("emacs" . 2) ("cs" . 1)))))
      (delete-directory org-directory t))))

(ert-deftest +tag-complete-pick-closes-tag ()
  (let ((+tag-complete--cache (cons (current-time) '(("emacs" . 2) ("cs" . 1)))))
    (with-temp-buffer
      (insert "* one :emacs")
      (let ((exit (plist-get (nthcdr 3 (+tag-complete-at-point)) :exit-function)))
        (funcall exit "emacs" 'finished)
        (should (equal (buffer-string) "* one :emacs:"))
        (backward-char)
        (funcall exit "emacs" 'exact)
        (should (equal (buffer-string) "* one :emacs:"))
        (should (eobp))))))
