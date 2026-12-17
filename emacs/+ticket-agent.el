;;; +ticket-agent.el --- launch a claude agent on a ticket -*- lexical-binding: t; -*-
;;
;; SPC w / SPC W on a ticket heading: a workmux worktree from a fresh
;; origin/HEAD with claude in it, in the tmux session named after the repo.
;; The heading's :ID: is also the claude session id, so running it again on
;; the same ticket reopens that conversation.  See "Ticket agents" in
;; doom-config.org.

(require 'org)
(require 'org-id)

(defconst +ticket-agent--uuid-re
  "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{4\\}-[0-9a-f]\\{12\\}\\'")

(defun +ticket-agent--prompt (title id)
  "The prompt for the ticket TITLE with org id ID."
  (format "Ticket '%s' (id:%s). Read it with vault_read and do it. When I say it's done, use the merge skill." title id))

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
    (unless (file-exists-p (expand-file-name ".git" repo))
      (user-error "Not a git repo: %s" repo))
    repo))

(defun +ticket-agent--branch (output)
  "The branch name in `workmux add' OUTPUT, or nil."
  (when (string-match "Branch: \\([^ \n]+\\)" output)
    (match-string 1 output)))

(defun +ticket-agent--sh (&rest args)
  "ARGS quoted into one shell command line."
  (mapconcat #'shell-quote-argument args " "))

(defun +ticket-agent--focus (worktree)
  "Bring Ghostty forward on the tmux window whose pane sits in WORKTREE."
  (let* ((panes (process-lines "tmux" "list-panes" "-a" "-F"
                               "#{window_id}\t#{pane_current_path}"))
         (window (seq-some (lambda (l)
                             (let ((f (split-string l "\t")))
                               (and (string-prefix-p (file-truename worktree)
                                                     (file-truename (cadr f)))
                                    (car f))))
                           panes))
         ;; most recently active client last
         (client (car (last (sort (process-lines "tmux" "list-clients" "-F"
                                                 "#{client_activity}\t#{client_name}")
                                  #'string<)))))
    (unless window (user-error "No tmux window in %s" worktree))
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
ON-DONE gets the output on success and returns the branch.  FOCUS: then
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
           (setq +ticket-agent--busy (delete id +ticket-agent--busy))
           (if (/= (process-exit-status proc) 0)
               (message "ticket agent failed: %s" (string-trim out))
             (let ((branch (funcall on-done out))
                   (default-directory dir)) ; the sentinel runs elsewhere
               (when focus
                 (+ticket-agent--focus
                  (car (process-lines "workmux" "path" branch))))))))))))

(defun +ticket-agent--worktree-p (repo branch)
  "Non-nil when workmux still has a worktree for BRANCH in REPO."
  (let ((default-directory (file-name-as-directory repo)))
    (zerop (call-process "workmux" nil nil nil "path" branch))))

(defun +ticket-agent-launch (&optional focus)
  "Launch, or reopen, a claude agent on the ticket at point.
FOCUS (SPC W): bring Ghostty forward on its tmux window."
  (interactive)
  (unless (derived-mode-p 'org-mode) (user-error "Not in an org buffer"))
  (org-back-to-heading t)
  (let* ((repo (+ticket-agent--repo))
         (session (file-name-nondirectory repo))
         (id (org-id-get-create))
         (branch (org-entry-get nil "WORKMUX"))
         (title (org-get-heading t t t t))
         (marker (point-marker)))
    (unless (string-match-p +ticket-agent--uuid-re id)
      (user-error "The heading's :ID: %s isn't a UUID, so it can't be a claude session id" id))
    ;; a second press before workmux answers would start a second agent
    (when (member id +ticket-agent--busy)
      (user-error "Still launching the agent on this ticket"))
    (if (and branch (+ticket-agent--worktree-p repo branch))
        ;; window open: workmux keeps it; closed: reopens it, claude --continue
        (+ticket-agent--run
         id repo (+ticket-agent--sh "workmux" "open" "-b" "-c" "--parent-session" session branch)
         focus (lambda (_) (message "agent on %s" branch) branch))
      (when (and branch (not (y-or-n-p (format "Worktree %s is gone. Start a fresh agent? " branch))))
        (user-error "Cancelled"))
      ;; the agent's time isn't mine: no auto clock-in on STRT
      (let ((org-after-todo-state-change-hook
             (remq 'my/org-clock-in-when-doing org-after-todo-state-change-hook)))
        (org-todo "STRT"))
      (message "launching an agent on %s…" title)
      (+ticket-agent--run
       id repo
       (concat "git fetch -q origin && "
               "{ tmux has-session -t " (shell-quote-argument (concat "=" session))
               " 2>/dev/null || " (+ticket-agent--sh "tmux" "new-session" "-d" "-s" session "-c" repo)
               "; } && "
               (+ticket-agent--sh "workmux" "add" "-A" "-b" "--base" "origin/HEAD"
                                  "--parent-session" session
                                  "-a" (concat "claude --session-id " id)
                                  "-p" (+ticket-agent--prompt title id)))
       focus
       (lambda (out)
         (let ((new (+ticket-agent--branch out)))
           (org-with-point-at marker (org-entry-put nil "WORKMUX" new))
           (message "agent on %s" new)
           new))))))

(defun +ticket-agent-launch-focus ()
  "Like `+ticket-agent-launch', then bring Ghostty forward on the agent."
  (interactive)
  (+ticket-agent-launch t))

(provide '+ticket-agent)
;;; +ticket-agent.el ends here
