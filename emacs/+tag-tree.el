;;; +tag-tree.el --- treemacs-like sidebar of the vault by node type -*- lexical-binding: t; -*-
;;
;; The tree nests by the current view's levels (by default the node type,
;; then each tree the type uses, in its :TREES: order), a tag standing for its
;; whole path; a node with :BELONGS: sits under its parent instead.  The definition comes from `+node-types',
;; the nodes from the org-roam db.  Rules: docs/2026-12-12-node-type-tree-design.md.

(require 'cl-lib)
(require 'subr-x)
(require 'svg)
(require '+node-types)

(declare-function org-fold-show-context "org-fold")
(declare-function org-roam-node-list "org-roam-node")
(declare-function org-roam-node-id "org-roam-node")
(declare-function org-roam-node-title "org-roam-node")
(declare-function org-roam-node-file "org-roam-node")
(declare-function org-roam-node-point "org-roam-node")
(declare-function org-roam-node-level "org-roam-node")
(declare-function org-roam-node-tags "org-roam-node")
(declare-function org-roam-node-properties "org-roam-node")

(defvar +tag-tree-buffer "*Tags*")
(defvar +tag-tree-width 40)

(defvar-local +tag-tree--root nil "(ROOT WARN BYID) from `+tag-tree--build'.")
(defvar-local +tag-tree--defs nil)
(defvar-local +tag-tree--open nil "Paths (lists of keys) currently expanded.")
(defvar-local +tag-tree--opens nil "View name → its `+tag-tree--open', kept while another view shows.")
(defvar +tag-tree-view
  (and (fboundp 'doom-store-get) (doom-store-get '+tag-tree-view))
  "Name of the view the sidebar shows (remembered); nil or unknown is the first.")

;;; Placement (pure: DEFS from `+node-types', NODES as plists)

(defun +tag-tree--prefix-p (a b)
  "Non-nil when list A is a prefix of list B."
  (and (<= (length a) (length b)) (equal a (cl-subseq b 0 (length a)))))

(defun +tag-tree--trees (type defs)
  (plist-get (cdr (assoc type (plist-get defs :types))) :trees))

(defun +tag-tree--type-of (node defs &optional parent-types)
  "The types NODE is placed under: its own type tags, else a type it gets
from its file (a heading) or from its parent (PARENT-TYPES), when one of
its own tags is in that type's trees."
  (let ((types (+node-types-type-tags defs)))
    (or (cl-remove-if-not (lambda (ty) (member ty (plist-get node :own))) types)
        (and (or (> (plist-get node :level) 0) parent-types)
             (cl-loop for ty in types
                      when (and (or (member ty parent-types)
                                    (and (> (plist-get node :level) 0)
                                         (member ty (plist-get node :inherited))))
                                (cl-some (lambda (tag) (member (car (+node-types-tag-tree tag defs))
                                                               (+tag-tree--trees ty defs)))
                                         (plist-get node :own)))
                      return (list ty))))))

(defun +tag-tree--paths-in (node tree defs)
  "NODE's own tags in TREE as full paths, deepest only."
  (let ((ps (delete-dups
             (cl-loop for tag in (plist-get node :own)
                      for hit = (+node-types-tag-tree tag defs)
                      when (equal (car hit) tree) collect (cdr hit)))))
    (cl-remove-if (lambda (p) (cl-some (lambda (q) (and (not (equal p q)) (+tag-tree--prefix-p p q))) ps))
                  ps)))

(defun +tag-tree--view-levels (type levels defs)
  "What a node of TYPE nests by under a view's LEVELS: tree ids and (type . TYPE).
A tree TYPE doesn't use is skipped; `rest' is TYPE's trees LEVELS doesn't name."
  (let ((trees (+tag-tree--trees type defs)) (named (cl-remove-if-not #'stringp levels)))
    ;; a level named twice (or a tree both named and in *) nests once, where it first comes
    (delete-dups
     (cl-loop for lv in levels
             append (pcase lv
                      ('type (list (cons 'type type)))
                      ('rest (cl-remove-if (lambda (tr) (member tr named)) trees))
                      (_ (and (member lv trees) (list lv))))))))

(defun +tag-tree--levels (node trees defs)
  "Alternative segment lists for NODE across TREES (a (type . T) in TREES is a fixed segment)."
  (let ((out (list nil)))
    (dolist (tree trees out)
      (let ((ps (if (consp tree) (list (list tree)) (+tag-tree--paths-in node tree defs))))
        (when ps
          (setq out (cl-loop for r in out
                             append (mapcar (lambda (p) (append r (mapcar (lambda (tag) (if (consp tag) tag (cons 'tag tag))) p)))
                                            ps))))))))

(defun +tag-tree--build (defs nodes &optional levels)
  "Place NODES under DEFS, nesting by a view's LEVELS (default: type, then its trees).
Returns (ROOT WARN BYID): ROOT is (KEY LABEL KIDS), WARN maps a node id to its
warnings, BYID an id to its node."
  (let ((levels (or levels '(type rest)))
        (byid (make-hash-table :test #'equal))
        (warn (make-hash-table :test #'equal))
        (root (list 'root nil nil)))
    (dolist (n nodes) (puthash (plist-get n :id) n byid))
    (cl-labels
        ((loop-p (n)
           ;; following :BELONGS: from N comes back to N
           (let ((seen nil) (at n))
             (while (and at (not (member (plist-get at :id) seen)))
               (push (plist-get at :id) seen)
               (setq at (gethash (plist-get at :belongs) byid)))
             (and at (equal (plist-get at :id) (plist-get n :id)))))
         (note (n msg) (cl-pushnew msg (gethash (plist-get n :id) warn) :test #'equal))
         (types-of (n visiting)
           (let* ((pid (plist-get n :belongs))
                  (parent (and pid (not (member pid visiting)) (not (loop-p n)) (gethash pid byid))))
             (+tag-tree--type-of n defs (and parent (types-of parent (cons (plist-get n :id) visiting))))))
         (trees-of (types) (delete-dups (mapcan (lambda (ty) (copy-sequence (+tag-tree--trees ty defs))) types)))
         (own-place (n types)
           (cl-loop for ty in types
                    append (+tag-tree--levels n (+tag-tree--view-levels ty levels defs) defs)))
         (paths (n visiting)
           ;; every path NODE shows at, each ending in its own (node . ID)
           (let* ((types (types-of n visiting))
                  (pid (plist-get n :belongs))
                  (parent (and pid (gethash pid byid)))
                  (leaf (list (cons 'node (plist-get n :id))))
                  (own (lambda () (mapcar (lambda (p) (append p leaf)) (own-place n types)))))
             (cond
              ((null types) (and (= (plist-get n :level) 0) (list (cons '(untyped) leaf))))
              ((and pid (not parent)) (note n "parent not found") (funcall own))
              ((and parent (loop-p n)) (note n "belongs loop") (funcall own))
              (parent
               (let ((pps (paths parent (cons (plist-get n :id) visiting))))
                 (if (null pps)
                     (progn (note n "parent is not in the tree") (funcall own))
                   ;; straight under the parent: its own tags would only nest it deeper
                   (mapcar (lambda (pp) (append pp leaf)) pps))))
              (t (funcall own)))))
         (put (path)
           (let ((at root))
             (dolist (key path)
               (let ((kid (assoc key (nth 2 at))))
                 (unless kid
                   (setq kid (list key nil nil))
                   (setf (nth 2 at) (append (nth 2 at) (list kid))))
                 (setq at kid))))))
      (dolist (e (plist-get defs :errors))
        (put (list '(errors) (cons 'error e))))
      (dolist (n nodes)
        (let ((types (types-of n nil)))
          (when (cdr types) (note n "more than one node type"))
          (when types
            (let ((used (trees-of types)))
              (dolist (tag (plist-get n :own))
                (let ((hit (+node-types-tag-tree tag defs)))
                  (cond ((and hit (not (member (car hit) used)))
                         (note n (format "%s isn't in this type's trees" tag)))
                        ((not (+node-types-defined-p tag defs))
                         (put (list '(unknown) (cons 'tag tag) (cons 'node (plist-get n :id))))))))))
          (mapc #'put (paths n nil)))))
    (list root warn byid)))

;;; Rendering

(defun +tag-tree--rank (key defs byid)
  "Sort key: errors, then nodes by title, then tags, then types (each in definition order).
Tags and types share a level only in a view led by a tree: there a type holds what has no tag."
  (pcase key
    ('(errors) '(0 . 0))
    (`(node . ,id) (cons 1 (downcase (or (plist-get (gethash id byid) :title) ""))))
    (`(type . ,ty) (cons 3 (or (cl-position ty (+node-types-type-tags defs) :test #'equal) 0)))
    (`(tag . ,tag) (cons 2 (or (cl-position tag (cl-loop for tr in (plist-get defs :trees)
                                                         append (mapcar #'car (plist-get (cdr tr) :tags)))
                                            :test #'equal)
                               9999)))
    ('(untyped) '(4 . 0))
    ('(unknown) '(5 . 0))
    (_ '(6 . 0))))

(defun +tag-tree--sorted (kids defs byid)
  (sort (copy-sequence kids)
        (lambda (a b)
          (let ((ra (+tag-tree--rank (car a) defs byid)) (rb (+tag-tree--rank (car b) defs byid))
                (na (and (eq (car-safe (car a)) 'node) (gethash (cdar a) byid)))
                (nb (and (eq (car-safe (car b)) 'node) (gethash (cdar b) byid))))
            (cond ((/= (car ra) (car rb)) (< (car ra) (car rb)))
                  ;; nodes of one file keep its order: a week's days, a concept's facets
                  ((and na nb (plist-get na :file) (equal (plist-get na :file) (plist-get nb :file)))
                   (< (plist-get na :pos) (plist-get nb :pos)))
                  ((stringp (cdr ra)) (string< (cdr ra) (cdr rb)))
                  (t (< (cdr ra) (cdr rb))))))))

(defun +tag-tree--count (entry)
  "Distinct nodes under ENTRY."
  (let (ids)
    (cl-labels ((walk (e) (when (eq (car-safe (car e)) 'node) (cl-pushnew (cdar e) ids :test #'equal))
                  (mapc #'walk (nth 2 e))))
      (mapc #'walk (nth 2 entry)))
    (length ids)))

(defface +tag-tree-total '((t :inherit default))
  "Sidebar: nodes anywhere under a branch; its colour is drawn at 35%." :group (quote org-faces))
(defface +tag-tree-direct '((t :inherit default))
  "Sidebar: entries right under a branch; its colour is drawn at 25%." :group (quote org-faces))

(defface +tag-tree-type '((t :weight bold))
  "Sidebar: a node type's name.  Colour lives in the icon, not the name." :group (quote org-faces))
(defface +tag-tree-tag '((t :weight bold))
  "Sidebar: a tag's name." :group (quote org-faces))
(defface +tag-tree-node '((t))
  "Sidebar: a note's title." :group (quote org-faces))
(defface +tag-tree-chevron '((t :inherit shadow))
  "Sidebar: the expand/collapse chevron." :group (quote org-faces))

(defface +tag-tree-guide '((t :inherit line-number))
  "Sidebar: indent guides; drawn faded three quarters into the background." :group (quote org-faces))

(defun +tag-tree--fade (face alpha)
  "FACE's foreground, ALPHA of it over the panel's background (1 = unchanged)."
  (let ((fg (face-foreground face nil t))
        (bg (or (and (bound-and-true-p solaire-mode) (face-background 'solaire-default-face nil t))
                (face-background 'default nil t))))
    (if (and (fboundp 'doom-blend) fg bg (color-defined-p fg) (color-defined-p bg))
        (doom-blend fg bg alpha)
      fg)))

(defun +tag-tree--colors ()
  "(GUIDE . CHEVRON) colours: the guide face faded far into the panel's background."
  (cons (+tag-tree--fade '+tag-tree-guide 0.25) (face-foreground '+tag-tree-chevron nil t)))

(defvar +tag-tree-row-height 1.2
  "A row's height, in lines of the sidebar's font (gaps from `+tag-tree-gaps' come on top).")

(defvar-local +tag-tree--lift 4
  "Half of (font ascent - descent) in px: how far a centred line's text sits above its middle.")

(defun +tag-tree--rail (depth kids open colors &optional gap)
  "The row's lead-in: DEPTH guides, then the chevron cell (\"│ │ ▸ \" as text).
Drawn as one SVG when Emacs can: 1px guides the full row high, so they join
across rows, and a thin chevron like VS Code's.  GAP px of extra room on top
are part of the image, so the guides run through them."
  (let ((text (concat (apply #'concat (make-list depth "│ ")) (cond ((not kids) "  ") (open "\xeab4 ") (t "\xeab6 ")))))
    (if (not (and (display-graphic-p) (image-type-available-p 'svg)))
        text
      ;; u: the chevron cell; g: one indent step, narrower than the cell.
      ;; Guide i sits under the chevron of the level-i ancestor.
      ;; the buffer's own font, zoom included (the frame's ignores text-scale)
      (let* ((u (* 2 (default-font-width))) (g (round (* 1.2 (default-font-width))))
             (h (round (* +tag-tree-row-height (default-font-height)))) (gap (or gap 0)) (hh (+ h gap))
             (svg (svg-create (+ (* depth g) u) hh)) (mid (+ gap (/ h 2.0))) (k (/ u 6.0)))
        (dotimes (i depth)
          (let ((x (+ (* i g) (/ u 2) 0.5)))
            (svg-line svg x 0 x hh :stroke (car colors) :stroke-width 1)))
        (when kids
          (let ((cx (+ (* depth g) (/ u 2.0))))
            (svg-polyline svg (if open
                                  `((,(- cx k) . ,(- mid (/ k 2))) (,cx . ,(+ mid (/ k 2))) (,(+ cx k) . ,(- mid (/ k 2))))
                                `((,(- cx (/ k 2)) . ,(- mid k)) (,(+ cx (/ k 2)) . ,mid) (,(- cx (/ k 2)) . ,(+ mid k))))
                          :stroke (cdr colors) :stroke-width 1.3 :fill "none"
                          :stroke-linecap "round" :stroke-linejoin "round")))
        ;; 'center would centre the text on the whole image; with a gap on top it
        ;; belongs in the middle of the lower H px (Emacs: ascent = H/2 + lift)
        (propertize text 'display
                    (svg-image svg :ascent (if (= gap 0) 'center
                                             (min 100 (round (* 100 (/ (+ gap (/ h 2.0) +tag-tree--lift) hh)))))))))))

(defun +tag-tree--counts (entry)
  "\" DIRECT TOTAL\": entries right under ENTRY, nodes anywhere under it,
pushed to the window's right edge (it follows resizes)."
  (let* ((total (+tag-tree--count entry)) (direct (length (nth 2 entry)))
         ;; the labels' own font and size, and dim: the name should win, the count is extra
         (num (lambda (n face alpha)
                (propertize (number-to-string n) 'face `(:foreground ,(+tag-tree--fade face alpha)))))
         (nums (concat (funcall num direct '+tag-tree-direct 0.25)
                       " "
                       (funcall num (if (> total 0) total direct) '+tag-tree-total 0.35)))
         ;; measured here: the side buffer's zoom changes the digits' width
         (w (+ (string-pixel-width nums (current-buffer)) (default-font-width))))
    (concat (propertize " " 'display `(space :align-to (- right (,w)))) nums)))

(defvar +tag-tree-icon-style 'type
  "How icons are coloured: `type' (each node type a hue from
`+tag-tree-icon-faces', its whole branch with it), `mono' (the text colour,
faded) or `kind' (types `org-level-1', tags `org-tag').")

(defvar +tag-tree-icon-faces
  '(font-lock-function-name-face font-lock-string-face font-lock-constant-face
    font-lock-type-face font-lock-keyword-face font-lock-builtin-face font-lock-variable-name-face)
  "Faces whose colours the node types take in turn, for the `type' icon style.")

(defun +tag-tree--icon-color (key path defs)
  "The colour of KEY's icon at PATH, per `+tag-tree-icon-style'."
  (pcase +tag-tree-icon-style
    ('mono (+tag-tree--fade 'default 0.6))
    ('kind (+tag-tree--fade (if (eq (car key) 'type) 'org-level-1 'org-tag) 0.85))
    ;; the hue of the type on the path; a tag above any type (a view led by a tree) has none
    (_ (if-let* ((ty (cdr (cl-find 'type path :key #'car-safe)))
                 (i (cl-position ty (+node-types-type-tags defs) :test #'equal)))
           (+tag-tree--fade (nth (mod i (length +tag-tree-icon-faces)) +tag-tree-icon-faces) 0.85)
         (+tag-tree--fade 'default 0.6)))))

(defvar +tag-tree-tag-tints
  '(nil (org-level-4 . 1.0) (org-level-2 . 0.25) (font-lock-type-face . 0.35)
    (org-tag . 0.25) (font-lock-string-face . 0.25)
    (org-level-1 . 0.3) (org-level-1 . 0.5) (org-level-2 . 0.6)   ; bluish
    (org-tag . 0.4) (org-tag . 0.6))                               ; purple
  "Colours to try on group names: nil is the text colour, (FACE . A) mixes A of
FACE's colour into it.  `my/tag-tree-cycle-tag-tint' steps through them.")

(defvar +tag-tree-tag-tint
  (if (fboundp 'doom-store-get) (doom-store-get '+tag-tree-tag-tint nil '(org-level-1 . 0.3)) '(org-level-1 . 0.3))
  "The entry of `+tag-tree-tag-tints' in use: the last one cycled to (kept in
`doom-store'), else blue at 30%.")

(defun +tag-tree--tag-color ()
  "The group names' colour, per `+tag-tree-tag-tint', or nil for the face's own."
  (when-let* ((tint +tag-tree-tag-tint)
              (hue (face-foreground (car tint) nil t)) (fg (face-foreground 'default nil t)))
    (if (and (fboundp 'doom-blend) (color-defined-p hue) (color-defined-p fg))
        (doom-blend hue fg (cdr tint))
      hue)))

(defun my/tag-tree-cycle-tag-tint ()
  "Try the next colour of `+tag-tree-tag-tints' on group names."
  (interactive)
  (let ((rest (cdr (member +tag-tree-tag-tint +tag-tree-tag-tints))))
    (setq +tag-tree-tag-tint (car (or rest +tag-tree-tag-tints))))
  (when (fboundp 'doom-store-put) (doom-store-put '+tag-tree-tag-tint +tag-tree-tag-tint))
  (+tag-tree--redraw)
  (message "group names %d/%d: %s → %s"
           (1+ (cl-position +tag-tree-tag-tint +tag-tree-tag-tints :test #'equal)) (length +tag-tree-tag-tints)
           (or +tag-tree-tag-tint "text colour") (or (+tag-tree--tag-color) "")))

(defun +tag-tree--icon (key path defs)
  "KEY's :ICON: and the gap after it, or \"\", coloured for PATH."
  (pcase key
    ((or `(type . ,tag) `(tag . ,tag))
     (if-let* ((icon (+node-types-icon tag defs)))
         ;; a fixed gap: a plain space is thin in the proportional font
         ;; smaller and a little faded: the Mono font blows glyphs up to a full cell
         (concat (propertize icon 'face `(:weight normal :height 0.95
                                          :family ,(or (bound-and-true-p nerd-icons-font-family) 'unspecified)
                                          :foreground ,(+tag-tree--icon-color key path defs)))
                 (propertize " " 'display '(space :width 1.2)))
       ""))
    (_ "")))

(defun +tag-tree--label (key byid warn)
  (pcase key
    ('(errors) (propertize "⚠ definition errors" 'face 'error))
    ('(untyped) "untyped")
    ('(unknown) (propertize "⚠ unknown tags" 'face 'warning))
    (`(error . ,e) (propertize e 'face 'error))
    (`(type . ,ty) (propertize ty 'face '+tag-tree-type))
    (`(tag . ,tag) (propertize tag 'face (if-let* ((c (+tag-tree--tag-color)))
                                            `(:foreground ,c :inherit +tag-tree-tag)
                                          '+tag-tree-tag)))
    (`(node . ,id)
     (concat (propertize (or (plist-get (gethash id byid) :title) "") 'face '+tag-tree-node)
             (when-let* ((w (gethash id warn)))
               (propertize (concat "  ⚠ " (string-join w ", ")) 'face 'warning))))))

(defvar +tag-tree-gaps '(:root 0.6 :group 0.25)
  "Extra space above a row, in lines of the sidebar's font: :root above a
top-level branch, :group above a branch inside one.  Notes get none.")

(defun +tag-tree--gap (depth kids node)
  "Pixels of space to leave above a row at DEPTH, or 0."
  (let ((k (cond ((= depth 0) :root) ((and kids (not node)) :group))))
    (if k (round (* (plist-get +tag-tree-gaps k) (default-font-height))) 0)))

(defun +tag-tree--render ()
  (let ((inhibit-read-only t) (line (line-number-at-pos))
        (defs +tag-tree--defs) (warn (nth 1 +tag-tree--root)) (byid (nth 2 +tag-tree--root))
        (colors (+tag-tree--colors)))
    ;; the font's real ascent/descent, from the text drawn last time
    (when-let* ((w (get-buffer-window nil t)) ((> (buffer-size) 0))
                (f (font-at (point-min) w)) (q (query-font f)))
      (setq +tag-tree--lift (/ (- (aref q 4) (aref q 5)) 2.0)))
    (erase-buffer)
    (cl-labels
        ((draw (entry path depth)
           (dolist (kid (+tag-tree--sorted (nth 2 entry) defs byid))
             (let* ((p (append path (list (car kid))))
                    (kids (nth 2 kid))
                    (open (member p +tag-tree--open))
                    (node (eq (car-safe (car kid)) 'node)))
               ;; guides, chevron and icon are a line-prefix, not text: a line starts at its name
               (insert (propertize
                        (concat (+tag-tree--label (car kid) byid warn)
                                (if kids (+tag-tree--counts kid) "")
                                "\n")
                        'line-prefix (concat (+tag-tree--rail depth kids open colors
                                                             (and (> (point) (point-min)) (+tag-tree--gap depth kids node)))
                                             (+tag-tree--icon (car kid) p defs))
                        '+tag-tree-path p '+tag-tree-kids (and kids t)
                        '+tag-tree-node (and node (gethash (cdar kid) byid))))
               (when open (draw kid p (1+ depth)))))))
      (draw (car +tag-tree--root) nil 0))
    (goto-char (point-min))
    (forward-line (1- line))))

;;; Data and commands

(defun +tag-tree--nodes ()
  "Every org-roam node as a plist (own tags: filetags, or the heading's TAGS)."
  (mapcar (lambda (n)
            (let* ((props (org-roam-node-properties n))
                   (level (org-roam-node-level n))
                   (all (org-roam-node-tags n))
                   (own (if (= level 0) all
                          (split-string (or (cdr (assoc "TAGS" props)) "") ":" t))))
              (list :id (org-roam-node-id n) :title (org-roam-node-title n)
                    :file (org-roam-node-file n) :pos (org-roam-node-point n)
                    :level level :own own
                    :inherited (cl-set-difference all own :test #'equal)
                    :belongs (car (+node-types--ids (cdr (assoc "BELONGS" props)))))))
          (org-roam-node-list)))

(defvar-local +tag-tree--nodes nil "The nodes last read from the db.")

(defun +tag-tree-refresh ()
  "Re-read the definition and the nodes, and redraw."
  (interactive)
  (setq +tag-tree--nodes (+tag-tree--nodes))
  (+tag-tree--rebuild))

(defun +tag-tree--rebuild ()
  "Re-place the nodes last read (e.g. under another view) and redraw."
  (setq +tag-tree--defs (+node-types)
        +tag-tree--root (+tag-tree--build +tag-tree--defs +tag-tree--nodes (cdr (+tag-tree--view))))
  (+tag-tree--render))

(defun +tag-tree-toggle ()
  "Expand or collapse the branch at point."
  (interactive)
  (when-let* ((p (and (get-text-property (point) '+tag-tree-kids)
                      (get-text-property (point) '+tag-tree-path))))
    (setq +tag-tree--open (if (member p +tag-tree--open) (delete p +tag-tree--open)
                            (cons p +tag-tree--open)))
    (+tag-tree--render)))

(defconst +tag-tree--by-type '("by type" type rest)
  "The built-in view, always first: each type, then its own trees.")

(defvar-local +tag-tree--draft nil "Levels the view editor is trying out, or nil.")

(defun +tag-tree--views (&optional defs)
  "((NAME . LEVELS)..): the built-in view by type, then the saved ones."
  (cons +tag-tree--by-type
        (cl-remove (car +tag-tree--by-type) (plist-get (or defs +tag-tree--defs) :views)
                   :key #'car :test #'equal)))

(defun +tag-tree--view ()
  "The view showing: (NAME . LEVELS), NAME nil for an unsaved one."
  (if +tag-tree--draft (cons nil +tag-tree--draft)
    (let ((vs (+tag-tree--views))) (or (assoc +tag-tree-view vs) (car vs)))))

(defun +tag-tree--level-name (lv)
  (pcase lv ('type "Type") ('rest "*")
         (_ (or (plist-get (cdr (assoc lv (plist-get +tag-tree--defs :trees))) :title) lv))))

(defun +tag-tree--level-of (name)
  "The level NAME (a tree title, Type or *) stands for, or nil."
  (pcase name ("Type" 'type) ("*" 'rest)
         (_ (car (cl-find name (plist-get +tag-tree--defs :trees)
                          :key (lambda (tr) (plist-get (cdr tr) :title)) :test #'equal)))))

(defun +tag-tree--header ()
  (let* ((vs (+tag-tree--views)) (v (+tag-tree--view)) (dim `(:foreground ,(+tag-tree--fade 'default 0.35))))
    (if (null (car v))
        (concat " " (propertize (mapconcat #'+tag-tree--level-name (cdr v) " › ") 'face '+tag-tree-type)
                (propertize "  unsaved" 'face dim))
      (concat " " (propertize (car v) 'face '+tag-tree-type)
              (propertize (format "  %d/%d" (1+ (cl-position (car v) vs :key #'car :test #'equal)) (length vs))
                          'face dim)))))

(defconst +tag-tree--help
  '(("RET" . "open the node, or expand") ("TAB" . "expand / collapse") ("S-TAB" . "fold everything")
    ("/" . "go to an entry by name") ("n N" . "next / previous match")
    ("v" . "next view") ("V" . "pick a view") ("c" . "build a view") ("m" . "change this view")
    ("d" . "delete the view") ("gr" . "re-read") ("q" . "close") ("?" . "this help"))
  "The sidebar's keys, as `+tag-tree-help' shows them.")

(defun +tag-tree-help ()
  "Show the sidebar's keys in the echo area."
  (interactive)
  (message "%s" (mapconcat (lambda (k) (concat (propertize (format "%5s" (car k)) 'face 'help-key-binding)
                                               "  " (cdr k)))
                           +tag-tree--help "\n")))

(defun +tag-tree--show (name draft)
  "Show view NAME (or the unsaved DRAFT levels), keeping each view's folds."
  (setf (alist-get (car (+tag-tree--view)) +tag-tree--opens nil nil #'equal) +tag-tree--open)
  (setq +tag-tree--draft draft)
  (unless draft
    (setq +tag-tree-view name)
    (when (fboundp 'doom-store-put) (doom-store-put '+tag-tree-view name)))
  (setq +tag-tree--open (alist-get (car (+tag-tree--view)) +tag-tree--opens nil nil #'equal))
  (+tag-tree--rebuild)
  (goto-char (point-min)))

(defun +tag-tree-next-view ()
  "Show the next saved view, round."
  (interactive)
  (let* ((vs (+tag-tree--views)) (i (or (cl-position (car (+tag-tree--view)) vs :key #'car :test #'equal) -1)))
    (+tag-tree--show (car (nth (mod (1+ i) (length vs)) vs)) nil)))

(defun +tag-tree-pick-view ()
  "Pick the view to show by name."
  (interactive)
  (+tag-tree--show (completing-read "View: " (mapcar #'car (+tag-tree--views)) nil t) nil))

(defvar +tag-tree-edit-buffer "*Tags view*")

(defvar-local +tag-tree--edit nil
  "In the view editor: (SIDEBAR FROM DRAFT OPEN TIMER), FROM the view being changed
(nil for a new one), DRAFT and OPEN the sidebar's to restore on cancel.")

(define-derived-mode +tag-tree-edit-mode fundamental-mode "Tags view"
  "Edit a sidebar view: one level per line, the sidebar regrouping as you go."
  (setq-local header-line-format '(:eval (+tag-tree--edit-header)))
  (add-hook 'after-change-functions #'+tag-tree--edit-changed nil t)
  (add-hook 'completion-at-point-functions #'+tag-tree--edit-capf nil t)
  (add-hook 'kill-buffer-hook #'+tag-tree--edit-restore nil t))

(defun +tag-tree--edit-names ()
  "Every level name the editor accepts: tree titles, Type, *."
  (with-current-buffer (car +tag-tree--edit)
    (append (mapcar (lambda (tr) (plist-get (cdr tr) :title)) (plist-get +tag-tree--defs :trees))
            '("Type" "*"))))

(defun +tag-tree--edit-lines ()
  "(LEVELS . UNKNOWN): the editor's lines read as levels, and the words that aren't any."
  (let (levels unknown)
    (dolist (line (split-string (buffer-string) "\n" t "[ \t]+"))
      (if-let* ((lv (with-current-buffer (car +tag-tree--edit) (+tag-tree--level-of line))))
          (push lv levels)
        (push line unknown)))
    (cons (nreverse levels) (nreverse unknown))))

(defun +tag-tree--edit-header ()
  (let ((unknown (cdr (+tag-tree--edit-lines))))
    (concat " " (if unknown
                    (propertize (concat "not a level: " (string-join unknown ", ")) 'face 'warning)
                  (propertize (string-join (+tag-tree--edit-names) "  ") 'face 'shadow))
            (propertize "   C-c C-c save · C-c C-k cancel" 'face 'shadow))))

(defun +tag-tree--edit-capf ()
  (list (line-beginning-position) (line-end-position) (+tag-tree--edit-names) :exclusive 'no))

(defun +tag-tree--edit-changed (&rest _)
  "Regroup the sidebar by the lines, once typing pauses."
  (let ((buf (current-buffer)))
    (when (timerp (nth 4 +tag-tree--edit)) (cancel-timer (nth 4 +tag-tree--edit)))
    (setf (nth 4 +tag-tree--edit)
          (run-with-idle-timer 0.15 nil (lambda () (when (buffer-live-p buf)
                                                     (with-current-buffer buf (+tag-tree--edit-preview))))))))

(defun +tag-tree--edit-preview ()
  (let ((levels (car (+tag-tree--edit-lines))) (side (car +tag-tree--edit)))
    (when (buffer-live-p side)
      (with-current-buffer side
        (unless (equal levels +tag-tree--draft)
          (setq +tag-tree--draft levels +tag-tree--open nil)
          (if-let* ((w (get-buffer-window side t))) (with-selected-window w (+tag-tree--rebuild))
            (+tag-tree--rebuild)))))))

(defun +tag-tree--edit-open (levels from)
  "Open the view editor under the sidebar, starting from LEVELS (view FROM, or nil)."
  (let ((side (current-buffer)) (buf (get-buffer-create +tag-tree-edit-buffer)))
    (with-current-buffer buf
      (let ((inhibit-modification-hooks t))
        (+tag-tree-edit-mode)
        (setq +tag-tree--edit (list side from (buffer-local-value '+tag-tree--draft side)
                                    (buffer-local-value '+tag-tree--open side) nil))
        (insert (mapconcat (lambda (lv) (with-current-buffer side (+tag-tree--level-name lv))) levels "\n"))))
    ;; the sidebar is a side window, which can't be split: the editor is the next slot on its side
    (let ((w (selected-window)))
      (select-window
       (display-buffer buf `(display-buffer-in-side-window
                             (side . ,(or (window-parameter w 'window-side) 'left))
                             (slot . ,(1+ (or (window-parameter w 'window-slot) 0)))
                             (window-height . ,(max 6 (+ 4 (length levels))))))))
    (goto-char (point-min))
    (+tag-tree--edit-preview)))

(defun +tag-tree--edit-close ()
  (let ((side (car +tag-tree--edit)) (win (get-buffer-window (current-buffer))))
    (remove-hook 'kill-buffer-hook #'+tag-tree--edit-restore t)
    (kill-buffer (current-buffer))
    (when (window-live-p win) (delete-window win))
    (when-let* ((w (and (buffer-live-p side) (get-buffer-window side t)))) (select-window w))))

(defun +tag-tree--edit-restore ()
  "Put the sidebar back as it was before the editor opened."
  (pcase-let ((`(,side ,_ ,draft ,open ,timer) +tag-tree--edit))
    (when (timerp timer) (cancel-timer timer))
    (when (buffer-live-p side)
      (with-current-buffer side
        (setq +tag-tree--draft draft +tag-tree--open open)
        (+tag-tree--rebuild)))))

(defun +tag-tree-edit-save ()
  "Save the edited view under a name (the view's own, when changing one)."
  (interactive)
  (pcase-let ((`(,levels . ,unknown) (+tag-tree--edit-lines))
              (`(,side ,from . ,_) +tag-tree--edit))
    (when unknown (user-error "Not a level: %s" (string-join unknown ", ")))
    (unless levels (user-error "No levels"))
    (let ((name (read-string "Save view as: " (unless (equal from (car +tag-tree--by-type)) from))))
      (with-current-buffer side
        (setq +tag-tree--draft levels)
        (+tag-tree-save-view name))
      (+tag-tree--edit-close))))

(defun +tag-tree-edit-cancel ()
  "Close the editor and put the sidebar back."
  (interactive)
  (+tag-tree--edit-restore)
  (+tag-tree--edit-close))

(defvar +tag-tree-edit-mode-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "C-c C-c") #'+tag-tree-edit-save)
    (define-key m (kbd "C-c C-k") #'+tag-tree-edit-cancel)
    m))

(defun +tag-tree-build-view ()
  "Build a view in the editor, from no levels."
  (interactive)
  (+tag-tree--edit-open nil nil))

(defun +tag-tree-change-view ()
  "Change the view showing in the editor."
  (interactive)
  (let ((v (+tag-tree--view))) (+tag-tree--edit-open (cdr v) (car v))))

(defun +tag-tree--views-marker ()
  "Marker of the heading the node-types node's :VIEWS: links to."
  (or (when-let* ((root (+node-types--goto +node-types-id))
                  (id (car (+node-types--ids (org-entry-get root "VIEWS")))))
        (+node-types--goto id))
      (user-error "No views heading: link one with :VIEWS: on the node-types node")))

(defun +tag-tree--write-views (fn)
  "Call FN at the views heading in its buffer, then save and re-read the definition."
  (let ((m (+tag-tree--views-marker)))
    (with-current-buffer (marker-buffer m)
      (when (buffer-modified-p) (user-error "%s has unsaved edits: save it first" (buffer-name)))
      (org-with-wide-buffer (goto-char m) (funcall fn))
      (save-buffer))
    ;; a save within the file's timestamp tick would leave the cached definition looking current
    (setq +node-types--cache nil)))

(defun +tag-tree--view-heading (name)
  "Move to view NAME's heading under the views heading at point; nil if none."
  (let* ((end (save-excursion (org-end-of-subtree t t)))
         (found (save-excursion
                  (cl-loop while (and (outline-next-heading) (< (point) end))
                           when (equal (+node-types--title) name) return (point)))))
    (when found (goto-char found))))

(defun +tag-tree-save-view (name)
  "Save the draft levels as view NAME in the vault (replacing a view of that name)."
  (when (or (string-empty-p name) (equal name (car +tag-tree--by-type)))
    (user-error "Pick another name"))
  (let ((text (mapconcat (lambda (lv) (pcase lv ('type "Type") ('rest "*")
                                        (_ (format "[[id:%s][%s]]" lv (+tag-tree--level-name lv)))))
                         +tag-tree--draft " ")))
    (+tag-tree--write-views
     (lambda ()
       (if (+tag-tree--view-heading name)
           (org-entry-put nil "LEVELS" text)
         (goto-char (org-end-of-subtree t t))
         (unless (bolp) (insert "\n"))
         (insert "** " name "\n")
         (forward-line -1)
         (org-entry-put nil "LEVELS" text))))
    (+tag-tree--show name nil)
    (message "Saved view %s" name)))

(defun +tag-tree-delete-view ()
  "Delete the view showing from the vault, after asking."
  (interactive)
  (let ((name (car (+tag-tree--view))))
    (cond ((equal name (car +tag-tree--by-type)) (user-error "The view by type is built in"))
          ((y-or-n-p (format "Delete view %s? " name))
           (+tag-tree--write-views
            (lambda () (when (+tag-tree--view-heading name)
                         (delete-region (point) (org-end-of-subtree t t)))))
           (+tag-tree--show (car +tag-tree--by-type) nil)
           (message "Deleted view %s" name)))))

(defun +tag-tree-fold-all ()
  "Collapse every branch, leaving point on the root it was under."
  (interactive)
  (let ((root (car (get-text-property (point) '+tag-tree-path))))
    (setq +tag-tree--open nil)
    (+tag-tree--render)
    (goto-char (point-min))
    (when-let* ((m (and root (text-property-search-forward '+tag-tree-path (list root) #'equal))))
      (goto-char (prop-match-beginning m)))))

(defvar-local +tag-tree--query nil "The last text searched with /, for n and N.")

(defun +tag-tree--matches (q)
  "Paths of every entry, in tree order, whose name contains Q (any case)."
  (let ((byid (nth 2 +tag-tree--root)) (warn (nth 1 +tag-tree--root)) (case-fold-search t) out)
    (cl-labels ((walk (entry path)
                  (dolist (kid (+tag-tree--sorted (nth 2 entry) +tag-tree--defs byid))
                    (let ((p (append path (list (car kid)))))
                      (when (string-match-p (regexp-quote q) (substring-no-properties
                                                              (+tag-tree--label (car kid) byid warn)))
                        (push p out))
                      (walk kid p)))))
      (walk (car +tag-tree--root) nil))
    (nreverse out)))

(defun +tag-tree--goto (path)
  "Open the branches above PATH, redraw, and put point on it."
  (dotimes (i (max 0 (1- (length path))))
    (cl-pushnew (seq-take path (1+ i)) +tag-tree--open :test #'equal))
  (+tag-tree--render)
  (goto-char (point-min))
  (when-let* ((m (text-property-search-forward '+tag-tree-path path #'equal)))
    (goto-char (prop-match-beginning m)))
  (hl-line-highlight))

(defun +tag-tree-search ()
  "Go to an entry by name as you type, folded or not: the branches above it
open, the rest of the tree stays as it was. RET stays there, C-g goes back;
n and N then go to the next and previous match."
  (interactive)
  (let ((win (selected-window)) (open +tag-tree--open) (start (point)))
    (cl-flet ((go (q)
                (with-selected-window win
                  (setq +tag-tree--open (copy-sequence open))
                  (if-let* ((path (and (not (string-empty-p q)) (car (+tag-tree--matches q)))))
                      (+tag-tree--goto path)
                    (+tag-tree--render)
                    (goto-char start)))))
      (condition-case nil
          (let ((q (minibuffer-with-setup-hook
                       (lambda () (add-hook 'post-command-hook (lambda () (go (minibuffer-contents))) nil t))
                     (read-string "Go to: "))))
            (unless (string-empty-p q) (setq +tag-tree--query q)))
        (quit (go ""))))))

(defun +tag-tree-search-next (&optional back)
  "Go to the next match of the last / search (the previous one with BACK), wrapping."
  (interactive)
  (if (not +tag-tree--query)
      (user-error "No search yet: press /")
    (let* ((ms (+tag-tree--matches +tag-tree--query))
           (ms (if back (reverse ms) ms))
           (here (get-text-property (point) '+tag-tree-path))
           (i (cl-position here ms :test #'equal)))
      (if (not ms)
          (user-error "No match for %s" +tag-tree--query)
        (+tag-tree--goto (or (and i (nth (1+ i) ms)) (car ms)))
        (message "%s  %d/%d" +tag-tree--query
                 (1+ (cl-position (get-text-property (point) '+tag-tree-path)
                                  (+tag-tree--matches +tag-tree--query) :test #'equal))
                 (length ms))))))

(defun +tag-tree-search-prev ()
  "Go to the previous match of the last / search, wrapping."
  (interactive)
  (+tag-tree-search-next t))

(defun +tag-tree-visit ()
  "Open the node at point in the main window, or toggle the branch at point."
  (interactive)
  (if-let* ((n (get-text-property (point) '+tag-tree-node)))
      (progn
        (select-window (or (window-in-direction 'right) (next-window)))
        (find-file (plist-get n :file))
        (goto-char (plist-get n :pos))
        (when (derived-mode-p 'org-mode) (org-fold-show-context)))
    (+tag-tree-toggle)))

(defvar +tag-tree--timer nil)

(defun +tag-tree--redraw ()
  "Refresh the sidebar, in its window so its point stays where it was."
  (when-let* ((buf (get-buffer +tag-tree-buffer)))
    (if-let* ((win (get-buffer-window buf t)))
        (with-selected-window win (+tag-tree-refresh))
      (with-current-buffer buf (+tag-tree-refresh)))))

(defun +tag-tree--after-save-h ()
  "Redraw the sidebar after an org file is saved.
On an idle timer, so org-roam's own after-save db update has run first."
  (when (and (derived-mode-p 'org-mode) (get-buffer +tag-tree-buffer))
    (when (timerp +tag-tree--timer) (cancel-timer +tag-tree--timer))
    (setq +tag-tree--timer (run-with-idle-timer 0.5 nil #'+tag-tree--redraw))))

(add-hook 'after-save-hook #'+tag-tree--after-save-h)

(defvar +tag-tree-mode-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "RET") #'+tag-tree-visit)
    (define-key m (kbd "TAB") #'+tag-tree-toggle)
    (define-key m (kbd "<backtab>") #'+tag-tree-fold-all)
    (define-key m (kbd "/") #'+tag-tree-search)
    (define-key m (kbd "n") #'+tag-tree-search-next)
    (define-key m (kbd "N") #'+tag-tree-search-prev)
    (define-key m (kbd "v") #'+tag-tree-next-view)
    (define-key m (kbd "V") #'+tag-tree-pick-view)
    (define-key m (kbd "c") #'+tag-tree-build-view)
    (define-key m (kbd "m") #'+tag-tree-change-view)
    (define-key m (kbd "d") #'+tag-tree-delete-view)
    (define-key m (kbd "?") #'+tag-tree-help)
    m))

(define-derived-mode +tag-tree-mode special-mode "Tags"
  "Sidebar of the vault by node type."
  (setq truncate-lines t
        left-margin-width 1)
  ;; a file-tree panel: a proportional font and the darker sidebar background treemacs gets
  (hl-line-mode 1)
  (buffer-face-set 'variable-pitch)
  ;; rows are as high as their guide image: redraw it at the new size on zoom
  (add-hook 'text-scale-mode-hook #'+tag-tree--render nil t)
  (when (fboundp 'solaire-mode) (solaire-mode 1))
  ;; the view bar in the panel's own background (solaire's header line is darker still)
  (face-remap-add-relative 'header-line :background
                           (face-background (if (bound-and-true-p solaire-mode) 'solaire-default-face 'default) nil t)
                           :box nil)
  ;; a tree panel: buffer name, mode and line/col say nothing here
  (setq-local mode-line-format nil
              header-line-format '(:eval (+tag-tree--header))))

(defun +tag-tree ()
  "Toggle the node-type sidebar on the left."
  (interactive)
  (if-let* ((win (get-buffer-window +tag-tree-buffer)))
      (delete-window win)
    (with-current-buffer (get-buffer-create +tag-tree-buffer)
      (unless (derived-mode-p '+tag-tree-mode) (+tag-tree-mode) (+tag-tree-refresh)))
    (select-window
     (display-buffer-in-side-window (get-buffer +tag-tree-buffer)
                                    `((side . left) (window-width . ,+tag-tree-width))))))

(provide '+tag-tree)
;;; +tag-tree.el ends here
