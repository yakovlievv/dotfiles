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
                 "Ticket 'fix the zoom' (id:abc). Take it with the ticket skill and do it. When I say it's done, use the done skill.")))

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

(defmacro ticket-agent-test--launch (props files &rest body)
  "Press SPC w on a ticket with PROPS, FILES in a fake ~/.claude; `cmd' is what ran."
  (declare (indent 2))
  `(let* ((repo (make-temp-file "ticket-agent-folder" t))
          (id "d7473113-9c8f-4ca8-b6ac-b691bcd8d1aa")
          (+ticket-agent--claude-dir (file-name-as-directory (make-temp-file "claude" t)))
          (+ticket-agent--busy nil)
          (org-todo-keywords '((sequence "TODO" "STRT" "|" "DONE")))
          cmd focused)
     (pcase-dolist (`(,f . ,text) ,files)
       (let ((f (expand-file-name f +ticket-agent--claude-dir)))
         (make-directory (file-name-directory f) t)
         (write-region text nil f nil 'quiet)))
     (with-temp-buffer
       (insert ":PROPERTIES:\n:REPO: " repo "\n:END:\n#+title: p\n\n* TODO it's a \"t\"\n:PROPERTIES:\n:ID: " id "\n" ,props ":END:\n")
       (org-mode)
       (goto-char (point-max))
       (cl-letf (((symbol-function '+ticket-agent--run) (lambda (_id _repo c &rest _) (setq cmd c)))
                 ((symbol-function '+ticket-agent--focus) (lambda (w) (setq focused w))))
         (+ticket-agent-launch t))
       ,@body)))

(ert-deftest ticket-agent-folder-without-git-gets-a-plain-window ()
  (ticket-agent-test--launch "" nil
    (should (string-match-p "tmux new-window" cmd))
    (should-not (string-match-p "workmux" cmd))
    (should (string-match-p (concat "session-id.*" id) cmd))
    (should (string-match-p "STRT it's a" (buffer-string)))))

(ert-deftest ticket-agent-closed-shell-session-is-resumed ()
  (let ((sid "a1b2c3d4-0000-4000-8000-000000000001"))
    (ticket-agent-test--launch (concat ":CLAUDE_SESSION: " sid "\n")
        `((,(concat "projects/x/" sid ".jsonl") . "{}"))
      (should (string-match-p (concat "resume.*" sid) cmd))
      (should (string-match-p "TODO it's a" (buffer-string))))))

(ert-deftest ticket-agent-live-session-is-focused-not-started-twice ()
  (ticket-agent-test--launch ""
      `(("sessions/1.json" . ,(format "{\"pid\":%d,\"sessionId\":\"d7473113-9c8f-4ca8-b6ac-b691bcd8d1aa\",\"tmux\":\"org:@5.%%10\"}" (emacs-pid)))
        ("sessions/2.json" . "not json"))
    (should-not cmd)
    (should (equal focused "@5"))))

(ert-deftest ticket-agent-dead-session-record-is-ignored ()
  (ticket-agent-test--launch ""
      '(("sessions/1.json" . "{\"pid\":99999999,\"sessionId\":\"d7473113-9c8f-4ca8-b6ac-b691bcd8d1aa\",\"tmux\":\"org:@5.%10\"}"))
    (should-not focused)
    (should cmd)))
