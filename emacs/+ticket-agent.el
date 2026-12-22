;;; +ticket-agent.el --- launch a claude agent on a ticket -*- lexical-binding: t; -*-
;;
;; SPC w / SPC W on a ticket heading: claude in a tmux window of the session
;; named after the ticket's folder; in a git repo it gets a workmux worktree
;; from a fresh origin/HEAD.  The heading's :ID: is also the claude session id
;; (or :CLAUDE_SESSION:, when a shell session took an existing ticket), so
;; running it again on the same ticket goes back to that conversation.  What the
;; agent does with the ticket is in the `ticket' and `done' skills
;; (dotfiles/claude/skills).  See "Ticket agents" in doom-config.org.

(require 'org)
(require 'org-id)

(defconst +ticket-agent--uuid-re
  "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{12\\}\\'")

(defun +ticket-agent--prompt (title id)
  "The prompt for the ticket TITLE with org id ID."
  (format "Ticket '%s' (id:%s). Take it with the ticket skill and do it. When I say it's done, use the done skill." title id))

(defun +ticket-agent--repo ()
  "The ticket's repo: the inherited :REPO: property, else ask and offer to save it."
  (let ((repo (org-entry-get nil "REPO" t)))
    (unless repo
      (setq repo (abbreviate-file-name
                  (directory-file-name (read-directory-name "Repo for this note: " "~/"))))
      (when (y-or-n-p (format "Save :REPO: %s on this note? " repo))
        (org-with-wide-buffer
         (goto-char (point-min))
         (org-entry-put nil "REPO" repo))))
    (setq repo (expand-file-name repo))
    (unless (file-directory-p repo)
      (user-error "No such folder: %s" repo))
    repo))

(defvar +ticket-agent--claude-dir (expand-file-name "~/.claude/"))

(defun +ticket-agent--live-window (session-id)
  "The tmux window id where claude session SESSION-ID is running, or nil."
  (seq-some
   (lambda (file)
     (let-alist (ignore-errors
                  (with-temp-buffer
                    (insert-file-contents file)
                    (json-parse-buffer :object-type 'alist :null-object nil)))
       (and (equal .sessionId session-id)
            (integerp .pid) (process-attributes .pid)
            (stringp .tmux) (string-match "@[0-9]+" .tmux)
            (match-string 0 .tmux))))
   (file-expand-wildcards (concat +ticket-agent--claude-dir "sessions/*.json"))))

(defun +ticket-agent--conversation-p (session-id)
  "Non-nil when claude has a saved conversation SESSION-ID."
  (file-expand-wildcards
   (concat +ticket-agent--claude-dir "projects/*/" session-id ".jsonl")))

(defun +ticket-agent--branch (output)
  "The branch name in `workmux add' OUTPUT, or nil."
  (when (string-match "Branch: \\([^ \n]+\\)" output)
    (match-string 1 output)))

(defun +ticket-agent--sh (&rest args)
  "ARGS quoted into one shell command line."
  (mapconcat #'shell-quote-argument args " "))

(defun +ticket-agent--worktree-window (worktree)
  "The tmux window whose pane sits in WORKTREE."
  (or (seq-some (lambda (l)
                  (let ((f (split-string l "\t")))
                    (and (string-prefix-p (file-truename worktree)
                                          (file-truename (cadr f)))
                         (car f))))
                (process-lines "tmux" "list-panes" "-a" "-F"
                               "#{window_id}\t#{pane_current_path}"))
      (user-error "No tmux window in %s" worktree)))

(defun +ticket-agent--focus (window)
  "Bring Ghostty forward on the tmux WINDOW."
  (let* (;; most recently active client last
         (client (car (last (sort (process-lines "tmux" "list-clients" "-F"
                                                 "#{client_activity}\t#{client_name}")
                                  #'string<)))))
    (if client
        (progn (call-process "tmux" nil nil nil "switch-client"
                             "-c" (cadr (split-string client "\t")) "-t" window)
               (call-process "open" nil nil nil "-a" "Ghostty"))
      (call-process "open" nil nil nil "-na" "Ghostty" "--args"
                    "-e" "tmux" "attach" "-t" window))))

(defvar +ticket-agent--busy nil
  "Ids of tickets whose workmux call is still running.")

(defun +ticket-agent--run (id repo cmd focus on-done)
  "Run shell CMD in REPO for ticket ID without blocking.
ON-DONE gets the output on success and returns the tmux window.  FOCUS: then
bring Ghostty forward on it.  While it runs, ID is in `+ticket-agent--busy'."
  (push id +ticket-agent--busy)
  (let* ((dir (file-name-as-directory repo))
         (default-directory dir)
         (buf (generate-new-buffer " *ticket-agent*")))
    (make-process
     :name "ticket-agent" :buffer buf :connection-type 'pipe
     :command (list shell-file-name shell-command-switch cmd)
     :sentinel
     (lambda (proc _)
       (when (memq (process-status proc) '(exit signal))
         (let ((out (with-current-buffer buf (buffer-string))))
           (kill-buffer buf)
           ;; claude needs a moment before its session shows up as live
           (run-at-time 5 nil (lambda () (setq +ticket-agent--busy (delete id +ticket-agent--busy))))
           (if (/= (process-exit-status proc) 0)
               (message "ticket agent failed: %s" (string-trim out))
             (let* ((default-directory dir) ; the sentinel runs elsewhere
                    (window (funcall on-done out)))
               (when focus (+ticket-agent--focus window))))))))))

(defun +ticket-agent--worktree-p (repo branch)
  "Non-nil when workmux still has a worktree for BRANCH in REPO."
  (let ((default-directory (file-name-as-directory repo)))
    (zerop (call-process "workmux" nil nil nil "path" branch))))

(defun +ticket-agent--branch-window (branch)
  "The tmux window of workmux BRANCH in `default-directory'."
  (+ticket-agent--worktree-window (car (process-lines "workmux" "path" branch))))

(defun +ticket-agent--ensure-session (session dir)
  "Shell command that makes tmux SESSION in DIR unless it exists."
  (concat "{ tmux has-session -t " (shell-quote-argument (concat "=" session))
          " 2>/dev/null || " (+ticket-agent--sh "tmux" "new-session" "-d" "-s" session "-c" dir)
          "; }"))

(defun +ticket-agent--window-command (session dir &rest claude-args)
  "Shell command that opens claude with CLAUDE-ARGS in a new window of tmux SESSION.
It prints the window's id.  No worktree: claude works in DIR itself."
  (concat (+ticket-agent--ensure-session session dir) " && "
          (+ticket-agent--sh "tmux" "new-window" "-d" "-P" "-F" "#{window_id}"
                             "-t" (concat "=" session ":") "-c" dir
                             (apply #'+ticket-agent--sh "claude" claude-args))))

(defun +ticket-agent--start (title)
  "Set the ticket at point to STRT for its agent on TITLE."
  ;; the agent's time isn't mine: no auto clock-in on STRT
  (let ((org-after-todo-state-change-hook
         (remq 'my/org-clock-in-when-doing org-after-todo-state-change-hook)))
    (org-todo "STRT"))
  (message "launching an agent on %s…" title))

(defun +ticket-agent-launch (&optional focus)
  "Launch, or go back to, a claude agent on the ticket at point.
FOCUS (SPC W): bring Ghostty forward on its tmux window."
  (interactive)
  (unless (derived-mode-p 'org-mode) (user-error "Not in an org buffer"))
  (org-back-to-heading t)
  (let* ((id (org-id-get-create))
         (session-id (or (org-entry-get nil "CLAUDE_SESSION") id))
         (branch (org-entry-get nil "WORKMUX"))
         (title (org-get-heading t t t t))
         (marker (point-marker))
         (live (+ticket-agent--live-window session-id)))
    (unless (string-match-p +ticket-agent--uuid-re session-id)
      (user-error "The heading's :ID: %s isn't a UUID, so it can't be a claude session id" session-id))
    ;; a second press before tmux answers would start a second agent
    (when (member id +ticket-agent--busy)
      (user-error "Still launching the agent on this ticket"))
    (if live
        (progn (message "agent on %s" title)
               (when focus (+ticket-agent--focus live)))
      (let* ((repo (+ticket-agent--repo))
             (session (file-name-nondirectory (directory-file-name repo)))
             (plain (lambda (out) (message "agent on %s" title) (string-trim out))))
        (cond
         ;; closed: workmux reopens it, claude --continue
         ((and branch (+ticket-agent--worktree-p repo branch))
          (+ticket-agent--run
           id repo (+ticket-agent--sh "workmux" "open" "-b" "-c" "--parent-session" session branch)
           focus (lambda (_) (message "agent on %s" branch) (+ticket-agent--branch-window branch))))
         ((and (not branch) (+ticket-agent--conversation-p session-id))
          (+ticket-agent--run
           id repo (+ticket-agent--window-command session repo "--resume" session-id)
           focus plain))
         ((not (file-exists-p (expand-file-name ".git" repo)))
          (+ticket-agent--start title)
          (+ticket-agent--run
           id repo (+ticket-agent--window-command session repo "--session-id" session-id
                                                  (+ticket-agent--prompt title id))
           focus plain))
         (t
          (when (and branch (not (y-or-n-p (format "Worktree %s is gone. Start a fresh agent? " branch))))
            (user-error "Cancelled"))
          (+ticket-agent--start title)
          (+ticket-agent--run
           id repo
           (concat "git fetch -q origin && "
                   (+ticket-agent--ensure-session session repo) " && "
                   (+ticket-agent--sh "workmux" "add" "-A" "-b" "--base" "origin/HEAD"
                                      "--parent-session" session
                                      "-a" (concat "claude --session-id " session-id)
                                      "-p" (+ticket-agent--prompt title id)))
           focus
           (lambda (out)
             (let ((new (+ticket-agent--branch out)))
               (org-with-point-at marker (org-entry-put nil "WORKMUX" new))
               (message "agent on %s" new)
               (+ticket-agent--branch-window new))))))))))

(defun +ticket-agent-launch-focus ()
  "Like `+ticket-agent-launch', then bring Ghostty forward on the agent."
  (interactive)
  (+ticket-agent-launch t))

(provide '+ticket-agent)
;;; +ticket-agent.el ends here
