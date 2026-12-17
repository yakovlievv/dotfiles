;;; +node-types.el --- the one reader of node types and tag trees -*- lexical-binding: t; -*-
;;
;; The definition lives in the vault (see docs/2026-12-12-node-type-tree-design.md):
;; the node-types node (`+node-types-id') has one heading per type with :TAG:
;; and :TREES: (links to tree roots), plus :MISC: (a link to the misc tags).
;; A tree is a heading whose nested headings carry :TAG:; nesting is the
;; hierarchy, a heading without :TAG: is grouping and is skipped.  Any tag
;; heading may set :ICON: (the glyph itself, e.g. a nerd-font character).  :VIEWS:
;; links a heading whose subheadings are the sidebar's views: each a :LEVELS:
;; order of tree links, Type (the node type) and * (the type's other trees).  Everything
;; that needs node types or tag trees calls `+node-types', never its own list.

(require 'cl-lib)
(require 'org)
(require 'org-id)
(require 'json)

(defvar +node-types-id "1490c8df-a6b2-4365-b72e-16114fb525d8"
  "ID of the node-types node, the only one code knows.")

(defvar +node-types--cache nil "(STAMP . RESULT).")

(defvar +node-types-changed-hook nil
  "Run after the definition is (re-)read, e.g. to refresh org's group tags.")

(defun +node-types--ids (s)
  "The ids of every id: link in string S."
  (let (out (start 0))
    (while (and s (string-match "id:\\([^]\n ]+\\)" s start))
      (push (match-string 1 s) out)
      (setq start (match-end 0)))
    (nreverse out)))

(defun +node-types--goto (id)
  "Visit the heading with ID (a marker), or nil."
  ;; org-id signals when ids aren't tracked: count that as not found (it lands in :errors)
  (when-let* ((loc (ignore-errors (org-id-find id 'marker)))) loc))

(defun +node-types--title ()
  (substring-no-properties (org-get-heading t t t t)))

(defun +node-types--walk (fn)
  "Call FN with (LEVEL TAG TITLE ICON) for every heading below the one at point."
  (let ((end (save-excursion (org-end-of-subtree t t)))
        (top (org-current-level)))
    (save-excursion
      (outline-next-heading)
      (while (and (< (point) end) (> (org-current-level) top))
        (funcall fn (org-current-level) (org-entry-get nil "TAG") (+node-types--title)
                 (org-entry-get nil "ICON"))
        (outline-next-heading)))))

(defun +node-types--tree (marker)
  "Read the tree rooted at MARKER: (TITLE NARROW ((TAG . PATH) ...) ((TAG . ICON) ...))."
  (with-current-buffer (marker-buffer marker)
    (org-with-wide-buffer
     (goto-char marker)
     (let ((title (+node-types--title))
           (narrow (equal (org-entry-get nil "AREA_RANK") "narrow"))
           stack tags icons)
       (+node-types--walk
        (lambda (level tag _ icon)
          (when (and tag icon) (push (cons tag icon) icons))
          (while (and stack (>= (caar stack) level)) (pop stack))
          (when tag
            (push (cons tag (append (reverse (mapcar #'cdr stack)) (list tag))) tags)
            (push (cons level tag) stack))))
       (list title narrow (nreverse tags) (nreverse icons))))))

(defun +node-types--files ()
  "The files the definition is read from, for the cache stamp.
shortcut: only the node-types node's file; a tree kept in another file
needs a refresh by hand (M-: (setq +node-types--cache nil)) until it counts."
  (let ((f (car (ignore-errors (org-id-find +node-types-id))))) (and f (list f))))

(defun +node-types--stamp ()
  (mapcar (lambda (f) (cons f (file-attribute-modification-time (file-attributes f))))
          (+node-types--files)))

(defun +node-types--read ()
  ;; a buffer still showing the file as it was before Syncthing (or anything else)
  ;; rewrote it would be read instead of the file: catch it up unless it has edits
  (dolist (f (+node-types--files))
    (when-let* ((buf (find-buffer-visiting f)))
      (with-current-buffer buf
        (unless (or (buffer-modified-p) (verify-visited-file-modtime buf))
          (revert-buffer t t t)))))
  (let ((root (+node-types--goto +node-types-id))
        types trees misc icons errors seen views)
    (if (not root)
        (push (format "node-types node %s not found" +node-types-id) errors)
      (let (tree-ids misc-ids view-ids)
        (with-current-buffer (marker-buffer root)
          (org-with-wide-buffer
           (goto-char root)
           (setq misc-ids (+node-types--ids (org-entry-get nil "MISC"))
                 view-ids (+node-types--ids (org-entry-get nil "VIEWS")))
           (+node-types--walk
            (lambda (_ tag title icon)
              (when (and tag icon) (push (cons tag icon) icons))
              (when tag
                (let ((ids (+node-types--ids (org-entry-get nil "TREES"))))
                  (push (list tag :title title :trees ids
                              :narrow (equal (org-entry-get nil "AREA_RANK") "narrow"))
                        types)
                  (setq tree-ids (append tree-ids ids))))))))
        (setq types (nreverse types))
        (dolist (id (delete-dups tree-ids))
          (if-let* ((m (+node-types--goto id)))
              (let ((tr (+node-types--tree m)))
                (setq icons (append icons (nth 3 tr)))
                (push (cons id tr) trees))
            (push (format "tree %s (in :TREES:) not found" id) errors)))
        (setq trees (nreverse trees))
        (dolist (id misc-ids)
          (if-let* ((m (+node-types--goto id)))
              (let ((tr (+node-types--tree m)))
                (setq icons (append icons (nth 3 tr))
                      misc (append misc (mapcar #'car (nth 2 tr)))))
            (push (format "misc tags %s (in :MISC:) not found" id) errors)))
        (dolist (id view-ids)
          (if-let* ((m (+node-types--goto id)))
              (dolist (v (+node-types--views m))
                (dolist (lv (cdr v))
                  (cond ((and (stringp lv) (not (assoc lv trees)))
                         (push (format "view %s: tree %s is in no type's :TREES:" (car v) lv) errors))
                        ((and (consp lv) (eq (car lv) 'bad))
                         (push (format "view %s: unknown level %s (a tree link, Type or *)" (car v) (cdr lv)) errors))))
                (push (cons (car v) (cl-remove-if #'consp (cdr v))) views))
            (push (format "views %s (in :VIEWS:) not found" id) errors)))
        ;; each tag is defined once: as a type, in one tree, or in misc
        (dolist (tag (append (mapcar #'car types)
                             (mapcan (lambda (tr) (mapcar #'car (nth 3 tr))) (copy-tree trees))
                             misc))
          (if (member tag seen)
              (push (format "tag %s is defined more than once" tag) errors)
            (push tag seen)))))
    (list :types types
          :trees (mapcar (lambda (tr) (list (car tr) :title (nth 1 tr) :narrow (nth 2 tr) :tags (nth 3 tr)))
                         trees)
          :misc misc
          :icons icons
          :views (nreverse views)
          :errors (nreverse errors))))

(defun +node-types--views (marker)
  "The views under the heading at MARKER: ((NAME . LEVELS)..), a level being
a tree id, `type', `rest' (for *) or (bad . WORD)."
  (with-current-buffer (marker-buffer marker)
    (org-with-wide-buffer
     (goto-char marker)
     (let (out)
       (+node-types--walk
        (lambda (_level _tag title _icon)
          (when-let* ((s (org-entry-get nil "LEVELS")))
            (let ((start 0) levels)
              (while (string-match "\\[\\[id:\\([^]]+\\)\\]\\(?:\\[[^]]*\\]\\)?\\]\\|\\S-+" s start)
                (push (cond ((match-beginning 1) (match-string 1 s))
                            ((equal (match-string 0 s) "Type") 'type)
                            ((equal (match-string 0 s) "*") 'rest)
                            (t (cons 'bad (match-string 0 s))))
                      levels)
                (setq start (match-end 0)))
              (push (cons title (nreverse levels)) out)))))
       (nreverse out)))))

(defun +node-types ()
  "The definition, as a plist:
 :types  ((TAG :title T :trees (ID..) :narrow BOOL)..)
 :trees  ((ID :title T :narrow BOOL :tags ((TAG . PATH)..))..)
 :misc   (TAG..)   :icons ((TAG . ICON)..)   :errors (STRING..)
 :views  ((NAME . LEVELS)..), LEVELS of tree ids, `type' and `rest' (*)
Re-read when the definition's file changes."
  (let ((stamp (+node-types--stamp)))
    (if (and +node-types--cache stamp (equal (car +node-types--cache) stamp))
        (cdr +node-types--cache)
      (let ((res (+node-types--read)))
        (setq +node-types--cache (cons stamp res))
        (run-hooks '+node-types-changed-hook)
        res))))

;;; Questions everyone asks

(defun +node-types-type-tags (&optional defs)
  (mapcar #'car (plist-get (or defs (+node-types)) :types)))

(defun +node-types-tag-tree (tag &optional defs)
  "(TREE-ID . PATH) for TAG, or nil when it is in no tree."
  (cl-loop for tr in (plist-get (or defs (+node-types)) :trees)
           for hit = (assoc tag (plist-get (cdr tr) :tags))
           when hit return (cons (car tr) (cdr hit))))

(defun +node-types-icon (tag &optional defs)
  "The :ICON: TAG's heading sets, or nil."
  (cdr (assoc tag (plist-get (or defs (+node-types)) :icons))))

(defun +node-types-defined-p (tag &optional defs)
  (let ((defs (or defs (+node-types))))
    (or (member tag (+node-types-type-tags defs))
        (member tag (plist-get defs :misc))
        (+node-types-tag-tree tag defs))))

(defun +node-types-wide-p (tag &optional defs)
  "Non-nil when TAG is a wide claim, for area ranking: a type or a tree tag,
unless that type or tree says :AREA_RANK: narrow."
  (let* ((defs (or defs (+node-types)))
         (type (assoc tag (plist-get defs :types)))
         (hit (+node-types-tag-tree tag defs)))
    (or (and type (not (plist-get (cdr type) :narrow)))
        (and hit (not (plist-get (cdr (assoc (car hit) (plist-get defs :trees))) :narrow))))))

(defun +node-types-org-groups (&optional defs)
  "The trees as `org-tag-persistent-alist' group tags (searching cs finds emacs)."
  (let (out)
    (dolist (tr (plist-get (or defs (+node-types)) :trees))
      (let ((tags (plist-get (cdr tr) :tags)))
        (dolist (cell tags)
          (let ((kids (cl-loop for (tag . path) in tags
                               when (equal (butlast path) (cdr cell)) collect tag)))
            (when kids
              (setq out (append out `((:startgrouptag) (,(car cell)) (:grouptags)
                                      ,@(mapcar #'list kids) (:endgrouptag)))))))))
    out))

(defun +node-types-json ()
  "The definition as JSON, for vault-backend."
  (let ((d (+node-types)))
    (json-encode
     `((types . ,(vconcat (mapcar (lambda (ty) `((tag . ,(car ty)) (title . ,(plist-get (cdr ty) :title))
                                                  (trees . ,(vconcat (plist-get (cdr ty) :trees)))))
                                  (plist-get d :types))))
       (trees . ,(vconcat (mapcar (lambda (tr) `((id . ,(car tr)) (title . ,(plist-get (cdr tr) :title))
                                                  (narrow . ,(if (plist-get (cdr tr) :narrow) t :json-false))
                                                  (tags . ,(vconcat (mapcar (lambda (c) `((tag . ,(car c)) (path . ,(vconcat (cdr c)))))
                                                                            (plist-get (cdr tr) :tags))))))
                                  (plist-get d :trees))))
       (misc . ,(vconcat (plist-get d :misc)))
       (errors . ,(vconcat (plist-get d :errors)))))))

;;; Notes by tag: the one place a tag search follows the tree

(defun +node-types-tag-family (tag &optional defs)
  "TAG and every tag under it in its tree: what asking for TAG means (cs → emacs)."
  (cons tag (cl-loop for tr in (plist-get (or defs (+node-types)) :trees)
                     append (cl-loop for (tg . path) in (plist-get (cdr tr) :tags)
                                     when (member tag (butlast path)) collect tg))))

(defun +node-types-families-json ()
  "Every defined tag's family as JSON {tag: [tag, ...]}, for vault-backend."
  (let ((d (+node-types)) (h (make-hash-table :test #'equal)))
    (dolist (tr (plist-get d :trees))
      (dolist (c (plist-get (cdr tr) :tags))
        (puthash (car c) (vconcat (+node-types-tag-family (car c) d)) h)))
    (json-encode h)))

(defvar +node-types--filetags nil
  "Alist DIR → (TIME TABLE . ANSWERS): TABLE a hash file → its filetags (one ripgrep
pass fills it), ANSWERS a hash tag → its sorted files, filled as tags are asked for.")

(defvar +node-types-filetags-ttl 5
  "Seconds a filetags table is trusted; files Syncthing or vault-api write show up after it.")

(defun +node-types-filetags-clear (&rest _)
  "Forget the filetags tables (run on save)."
  (setq +node-types--filetags nil))

(defun +node-types--filetags-table (dir)
  "(TABLE . ANSWERS) for DIR: file → filetags for every vault .org file under DIR
(archive, templates, config left out), and the answers given from it so far."
  (let ((hit (assoc dir +node-types--filetags)))
    (if (and hit (< (float-time (time-since (cadr hit))) +node-types-filetags-ttl))
        (cddr hit)
      (let ((table (make-hash-table :test #'equal)))
        (with-temp-buffer
          (call-process (or (executable-find "rg") "rg") nil t nil
                        "--no-messages" "--no-heading" "--with-filename" "--max-count" "1"
                        "--glob" "*.org" "--glob" "!**/archive/**"
                        "--glob" "!**/templates/**" "--glob" "!**/config/**"
                        "-e" "^#\\+(?i:filetags):" dir)
          (goto-char (point-min))
          (while (re-search-forward "^\\(.+?\\.org\\):#\\+[A-Za-z]+:\\(.*\\)$" nil t)
            (puthash (match-string 1) (split-string (match-string 2) "[: \t]+" t) table)))
        (let ((cell (cons table (make-hash-table :test #'equal))))
          (setf (alist-get dir +node-types--filetags nil nil #'equal) (cons (current-time) cell))
          cell)))))

(defun +node-types-notes-with-tag (tag &optional dir defs)
  "Vault files whose #+filetags carry TAG or a tag under it in its tree, sorted.
DIR defaults to `org-directory'. Fast: one cached ripgrep pass, then a hash scan."
  (let* ((dir (file-name-as-directory (expand-file-name (or dir org-directory))))
         (cell (+node-types--filetags-table dir))
         (memo (and (null defs) (cdr cell)))) ; an explicit DEFS (tests) is never memoized
    (copy-sequence
     (or (and memo (gethash tag memo))
         (let ((fam (+node-types-tag-family tag defs)) out)
           (maphash (lambda (f tags) (when (cl-some (lambda (tg) (member tg fam)) tags) (push f out)))
                    (car cell))
           (setq out (sort out #'string<))
           (when memo (puthash tag out memo))
           out)))))

(add-hook 'after-save-hook #'+node-types-filetags-clear)
(add-hook '+node-types-changed-hook #'+node-types-filetags-clear) ; a new tree changes every answer

(provide '+node-types)
;;; +node-types.el ends here
