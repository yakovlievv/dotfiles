;;; tag-tree-test.el --- tests for +tag-tree.el -*- lexical-binding: t; -*-
;;
;; Uses the definition fixture of node-types-test.el (its tests unbound here).
;; emacs -Q --batch -L ~/.config/emacs/.local/straight/build-31.1/org \
;;   -l ~/.config/doom/tests/tag-tree-test.el -f ert-run-tests-batch-and-exit

(load (expand-file-name "node-types-test.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(dolist (test (ert-select-tests t t)) (ert-make-test-unbound (ert-test-name test)))
(add-to-list 'load-path (expand-file-name ".." +node-types-test--dir))
(require '+tag-tree)

(defun +tag-tree-test--node (id title own &rest more)
  (append more (list :id id :title title :own own :level 0 :inherited nil)))

(defun +tag-tree-test--draw (defs nodes &optional levels)
  "Render NODES under DEFS (by a view's LEVELS) with every branch open."
  (with-temp-buffer
    (+tag-tree-mode)
    (setq +tag-tree--defs defs
          +tag-tree--root (+tag-tree--build defs nodes levels))
    (cl-labels ((all (e path) (cl-loop for k in (nth 2 e)
                                       for p = (append path (list (car k)))
                                       when (nth 2 k) collect p and append (all k p))))
      (setq +tag-tree--open (all (car +tag-tree--root) nil)))
    (+tag-tree--render)
    ;; each line with its line-prefix (guides, chevron, icon) in front, as it shows
    (goto-char (point-min))
    (let (out)
      (while (not (eobp))
        (push (concat (substring-no-properties (or (get-text-property (point) 'line-prefix) ""))
                      (buffer-substring-no-properties (point) (line-end-position)) "\n")
              out)
        (forward-line 1))
      (apply #'concat (nreverse out)))))

(ert-deftest +tag-tree-places-by-type-trees-and-children-straight-under-parent ()
  (+node-types-test--with-def
    (let ((nodes (list (+tag-tree-test--node "sys" "sleep optimization system" '("system" "askesis"))
                       (+tag-tree-test--node "comp" "current sleep setup" '("component" "askesis" "ai_gen") :belongs "sys")
                       (+tag-tree-test--node "csub" "cs part" '("sub" "cs") :belongs "sys")
                       (+tag-tree-test--node "h" "a heading" '("component") :level 1 :inherited '("system" "askesis"))
                       (+tag-tree-test--node "h2" "stray heading" '("ai_gen") :level 1 :inherited '("atomic"))
                       (+tag-tree-test--node "em" "emacs note" '("atomic" "emacs"))
                       (+tag-tree-test--node "cso" "cs only" '("atomic" "cs"))
                       (+tag-tree-test--node "two" "two domains" '("atomic" "web" "askesis"))
                       (+tag-tree-test--node "bad" "bad tags" '("atomic" "sub" "zzz"))
                       (+tag-tree-test--node "orph" "orphan" '("atomic") :belongs "missing")
                       (+tag-tree-test--node "la" "loop a" '("atomic") :belongs "lb")
                       (+tag-tree-test--node "lb" "loop b" '("atomic") :belongs "la")
                       (+tag-tree-test--node "pl" "plain" '("ai_gen")))))
      (should (equal (+tag-tree-test--draw (+node-types) nodes) "\
 ⚠ definition errors 4 4
│   tree nowhere (in :TREES:) not found
│   view broken view: tree nowhere2 is in no type's :TREES:
│   view broken view: unknown level Foo (a tree link, Type or *)
│   tag web is defined more than once
 A atomic 6 7
│   bad tags  ⚠ sub isn't in this type's trees
│   loop a  ⚠ belongs loop
│   loop b  ⚠ belongs loop
│   orphan  ⚠ parent not found
│  C cs 3 3
│ │   cs only
│ │  unix 1 1
│ │ │  emacs 1 1
│ │ │ │   emacs note
│ │  web 1 1
│ │ │   two domains
│  askesis 1 1
│ │   two domains
 system 2 4
│  askesis 1 3
│ │  sleep optimization system 2 2
│ │ │   cs part
│ │ │   current sleep setup
│  component 1 1
│ │   a heading
 untyped 1 1
│   plain
 ⚠ unknown tags 1 1
│  zzz 1 1
│ │   bad tags  ⚠ sub isn't in this type's trees
")))))

(ert-deftest +tag-tree-keeps-file-order-within-a-file ()
  (+node-types-test--with-def
    (let ((nodes (list (+tag-tree-test--node "wk" "Week 50" '("system" "askesis") :file "w.org" :pos 1)
                       (+tag-tree-test--node "thu" "Thursday" '("component") :belongs "wk" :file "w.org" :pos 30 :level 1)
                       (+tag-tree-test--node "tue" "Tuesday" '("component") :belongs "wk" :file "w.org" :pos 10 :level 1)
                       (+tag-tree-test--node "fri" "Friday" '("component") :belongs "wk" :file "w.org" :pos 40 :level 1)
                       (+tag-tree-test--node "x" "Another" '("component") :belongs "wk" :file "x.org" :pos 5))))
      (should (equal (+tag-tree-test--draw (+node-types) nodes) "\
 ⚠ definition errors 4 4
│   tree nowhere (in :TREES:) not found
│   view broken view: tree nowhere2 is in no type's :TREES:
│   view broken view: unknown level Foo (a tree link, Type or *)
│   tag web is defined more than once
 system 1 5
│  askesis 1 5
│ │  Week 50 4 4
│ │ │   Another
│ │ │   Tuesday
│ │ │   Thursday
│ │ │   Friday
")))))

(ert-deftest +tag-tree-matches-in-tree-order ()
  (+node-types-test--with-def
    (let ((nodes (list (+tag-tree-test--node "em" "emacs note" '("atomic" "emacs"))
                       (+tag-tree-test--node "cso" "cs only" '("atomic" "cs")))))
      (with-temp-buffer
        (setq +tag-tree--defs (+node-types)
              +tag-tree--root (+tag-tree--build +tag-tree--defs nodes))
        (should (equal (+tag-tree--matches "EMACS")
                       '(((type . "atomic") (tag . "cs") (tag . "unix") (tag . "emacs"))
                         ((type . "atomic") (tag . "cs") (tag . "unix") (tag . "emacs") (node . "em")))))
        (should-not (+tag-tree--matches "zzz"))))))

(ert-deftest +tag-tree-a-view-reorders-the-levels ()
  (+node-types-test--with-def
    (let ((nodes (list (+tag-tree-test--node "em" "emacs note" '("atomic" "emacs"))
                       (+tag-tree-test--node "cso" "cs only" '("atomic" "cs"))
                       (+tag-tree-test--node "sys" "sleep system" '("system" "askesis" "component"))
                       (+tag-tree-test--node "comp" "sleep setup" '("system" "askesis") :belongs "sys")
                       (+tag-tree-test--node "bare" "no domain" '("system" "sub")))))
      (should (equal (+tag-tree-test--draw (+node-types) nodes '("domain" type rest)) "\
 ⚠ definition errors 4 4
│   tree nowhere (in :TREES:) not found
│   view broken view: tree nowhere2 is in no type's :TREES:
│   view broken view: unknown level Foo (a tree link, Type or *)
│   tag web is defined more than once
 C cs 2 2
│  unix 1 1
│ │  emacs 1 1
│ │ │  A atomic 1 1
│ │ │ │   emacs note
│  A atomic 1 1
│ │   cs only
 askesis 1 2
│  system 1 2
│ │  component 1 2
│ │ │  sleep system 1 1
│ │ │ │   sleep setup
 system 1 1
│  sub 1 1
│ │   no domain
")))))

(ert-deftest +tag-tree-saves-and-deletes-views-in-the-definition ()
  (+node-types-test--with-def
    (with-temp-buffer
      (+tag-tree-mode)
      (let ((+tag-tree-view nil))
        (setq +tag-tree--defs (+node-types) +tag-tree--draft '("domain" type rest))
        (+tag-tree-save-view "subj")
        (should (equal (assoc "subj" (plist-get (+node-types) :views)) '("subj" "domain" type rest)))
        (should (equal (car (+tag-tree--view)) "subj"))
        ;; saving again under the name replaces its levels
        (setq +tag-tree--draft '(type))
        (+tag-tree-save-view "subj")
        (should (equal (assoc "subj" (plist-get (+node-types) :views)) '("subj" type)))
        (should-error (progn (setq +tag-tree--draft '(type)) (+tag-tree-save-view "by type")))
        (setq +tag-tree--draft nil)
        (cl-letf (((symbol-function 'y-or-n-p) #'always))
          (+tag-tree-delete-view))
        (should-not (assoc "subj" (plist-get (+node-types) :views)))
        (should (equal (car (+tag-tree--view)) "by type"))
        (should (assoc "by domain" (plist-get (+node-types) :views)))))))

(ert-deftest +tag-tree-saves-a-view-under-the-views-heading ()
  (+node-types-test--with-def
    (with-temp-buffer
      (+tag-tree-mode)
      (let ((+tag-tree-view nil))
        (with-current-buffer (find-file-noselect file)
          (goto-char (point-max)) (insert "* After the views\n") (save-buffer))
        (setq +tag-tree--defs (+node-types) +tag-tree--draft '(type))
        (+tag-tree-save-view "new one")
        (should (assoc "new one" (plist-get (+node-types) :views)))))))

(ert-deftest +tag-tree-a-level-named-twice-nests-once ()
  (+node-types-test--with-def
    (let ((d (+node-types)))
      (should (equal (+tag-tree--view-levels "system" '(rest type "domain" rest type) d)
                     '("parts" (type . "system") "domain"))))))
