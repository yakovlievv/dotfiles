;;; +belongs.el --- :BELONGS: written for you -*- lexical-binding: t; -*-
;;
;; The rule is the vault note "Node :BELONGS:" (id:996d3cdd-2fce-43fa-a179-3644be91ace4).
;; - On save of a system, project, concept or weekly note, every heading node in it
;;   without :BELONGS: (sessions left out: they move to their day) gets one: an id link to its nearest parent node (the
;;   heading node above it, else the file). Extracting a heading into its own
;;   file then keeps its parent.
;; - Creating a new note with node insert from inside a concept note asks
;;   "Part of <concept>?": links can't tell "part of" from "related".
;; An existing :BELONGS: is never overwritten.

(require 'cl-lib)
(require 'org)
(require 'org-id)

(declare-function org-roam-db-node-p "org-roam-db")
(declare-function org-roam-capture--get "org-roam-capture")
(declare-function org-capture-get "org-capture")

(defvar +belongs-parent-types '("system" "project" "concept" "weekly")
  "Node types whose heading nodes get :BELONGS: on save. A weekly note's
heading nodes are its days.")

(defun +belongs--filetags ()
  (mapcan (lambda (v) (split-string v "[: \t]+" t))
          (cdr (assoc "FILETAGS" (org-collect-keywords '("FILETAGS"))))))

(defun +belongs--node-p ()
  "Non-nil when the heading at point is a node: an id, not a task, not excluded."
  (if (fboundp 'org-roam-db-node-p)
      (org-roam-db-node-p)          ; the vault's own rule (tasks are not nodes)
    (and (org-entry-get nil "ID" nil t)
         (not (org-get-todo-state))
         (not (org-entry-get nil "ROAM_EXCLUDE")))))

(defun +belongs--session-p ()
  "Non-nil when the heading at point is a session: it has :AREA: (a past session
keeps only that and its clock), or its own text has an active timestamp with a
time. Sessions move to their day, so they're entries, not parts."
  (or (org-entry-get nil "AREA")
   (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (outline-next-heading) (point))))
      (re-search-forward "<[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\} [^>\n]*[0-9]\\{1,2\\}:[0-9]\\{2\\}[^>\n]*>" end t)))))

(defun +belongs--file-node ()
  "(ID . TITLE) of the buffer's file node, or nil."
  (save-excursion
    (goto-char (point-min))
    (when-let* ((id (org-entry-get nil "ID")))
      (cons id (or (cadr (assoc "TITLE" (org-collect-keywords '("TITLE"))))
                   (and buffer-file-name (file-name-base buffer-file-name))
                   id)))))

(defun +belongs--parent ()
  "(ID . TITLE) of the nearest node above the heading at point, else the file node."
  (save-excursion
    (or (cl-loop while (org-up-heading-safe)
                 when (+belongs--node-p)
                 return (cons (org-entry-get nil "ID") (org-get-heading t t t t)))
        (+belongs--file-node))))

(defun +belongs--link (node)
  (format "[[id:%s][%s]]" (car node) (cdr node)))

(defun +belongs-fill ()
  "Give every heading node of a system, project or concept note without
:BELONGS: its nearest parent node. Returns how many it wrote."
  (let ((n 0))
    (when (and (derived-mode-p 'org-mode)
               (cl-intersection (+belongs--filetags) +belongs-parent-types :test #'equal))
      (org-with-wide-buffer
       (goto-char (point-min))
       ;; only headings that carry an id can be nodes: jump between :ID: lines
       (while (re-search-forward "^[ \t]*:ID:[ \t]" nil t)
         (save-excursion
           (when (and (org-at-property-p)
                      (ignore-errors (org-back-to-heading t) t)
                      (+belongs--node-p)
                      (not (+belongs--session-p))
                      (not (org-entry-get nil "BELONGS")))
             (when-let* ((parent (+belongs--parent)))
               (org-entry-put nil "BELONGS" (+belongs--link parent))
               (cl-incf n)))))))
    n))

(defun +belongs--vault-file-p ()
  "The buffer visits a vault note that isn't archived."
  (and buffer-file-name
       (boundp 'org-roam-directory)
       (file-in-directory-p buffer-file-name org-roam-directory)
       (not (string-match-p "/archive/" buffer-file-name))))

(defun +belongs-before-save-h ()
  (when (and (derived-mode-p 'org-mode) (+belongs--vault-file-p))
    (+belongs-fill)))

(defun +belongs-new-node-h ()
  "In a node insert started from a concept note, ask whether the new note is part of it."
    ;; at this hook org-roam hasn't copied :finalize into its plist yet: it is still org-capture's
  (when (eq (or (org-capture-get :finalize) (org-roam-capture--get :finalize)) 'insert-link)
    (when-let* ((loc (org-roam-capture--get :call-location))
                (origin (marker-buffer loc))
                (concept (with-current-buffer origin
                           (and (derived-mode-p 'org-mode)
                                (member "concept" (+belongs--filetags))
                                (+belongs--file-node)))))
      (when (and (not (org-entry-get nil "BELONGS"))
                 (y-or-n-p (format "Part of %s? " (cdr concept))))
        (org-entry-put nil "BELONGS" (+belongs--link concept))))))

(add-hook 'before-save-hook #'+belongs-before-save-h)
(with-eval-after-load 'org-roam-capture
  (add-hook 'org-roam-capture-new-node-hook #'+belongs-new-node-h))

(provide '+belongs)
;;; +belongs.el ends here
