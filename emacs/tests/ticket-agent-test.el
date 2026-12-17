;;; ticket-agent-test.el --- tests for +ticket-agent.el -*- lexical-binding: t; -*-
;;
;; emacs -Q --batch -L ~/.config/emacs/.local/straight/build-31.1/org \
;;   -l ~/dotfiles/emacs/tests/ticket-agent-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(load (expand-file-name "../+ticket-agent.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

(ert-deftest ticket-agent-prompt-has-title-and-id ()
  (should (equal (+ticket-agent--prompt "fix the zoom" "abc")
                 "Ticket 'fix the zoom' (id:abc). Read it with vault_read and do it. When I say it's done, use the merge skill.")))

(ert-deftest ticket-agent-branch-from-workmux-output ()
  (should (equal (+ticket-agent--branch
                  "  Branch: add-hello-file\n✓ Successfully created worktree\n")
                 "add-hello-file"))
  (should-not (+ticket-agent--branch "Error: nope")))

(ert-deftest ticket-agent-repo-inherited-from-the-note ()
  (let ((repo (make-temp-file "ticket-agent-repo" t)))
    (make-directory (expand-file-name ".git" repo))
    (with-temp-buffer
      (insert ":PROPERTIES:\n:REPO: " repo "\n:END:\n#+title: proj\n\n* TMN\n** TODO a ticket\n")
      (org-mode)
      (goto-char (point-max))
      (should (equal (+ticket-agent--repo) repo)))))

(ert-deftest ticket-agent-repo-asked-and-saved-on-the-file ()
  (let ((repo (make-temp-file "ticket-agent-repo" t)))
    (make-directory (expand-file-name ".git" repo))
    (with-temp-buffer
      (insert ":PROPERTIES:\n:ID: x\n:END:\n#+title: proj\n\n* TODO a ticket\n")
      (org-mode)
      (goto-char (point-max))
      (cl-letf (((symbol-function 'read-directory-name) (lambda (&rest _) repo))
                ((symbol-function 'y-or-n-p) (lambda (_) t)))
        (should (equal (+ticket-agent--repo) repo)))
      ;; written to the file drawer, not the heading
      (should (equal (org-with-point-at 1 (org-entry-get nil "REPO"))
                     (abbreviate-file-name repo)))
      (should-not (save-excursion (org-back-to-heading) (org-entry-get nil "REPO"))))))

(ert-deftest ticket-agent-uuid-check ()
  (should (string-match-p +ticket-agent--uuid-re "d7473113-9c8f-4ca8-b6ac-b691bcd8d1aa"))
  (should-not (string-match-p +ticket-agent--uuid-re "src-piano")))

(ert-deftest ticket-agent-second-press-while-launching-is-refused ()
  (let* ((repo (make-temp-file "ticket-agent-repo" t))
         (id "d7473113-9c8f-4ca8-b6ac-b691bcd8d1aa")
         (+ticket-agent--busy (list id))
         launched)
    (make-directory (expand-file-name ".git" repo))
    (with-temp-buffer
      (insert ":PROPERTIES:\n:REPO: " repo "\n:END:\n#+title: p\n\n* TODO t\n:PROPERTIES:\n:ID: " id "\n:END:\n")
      (org-mode)
      (goto-char (point-max))
      (cl-letf (((symbol-function 'make-process) (lambda (&rest _) (setq launched t))))
        (should-error (+ticket-agent-launch) :type 'user-error))
      (should-not launched)
      (should (string-match-p "TODO t" (buffer-string))))))
