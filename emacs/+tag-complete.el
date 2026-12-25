;;; +tag-complete.el --- suggest vault tags while typing them -*- lexical-binding: t; -*-
;;
;; A completion-at-point function for the two places tags are written, a
;; heading's end and #+filetags:. Company shows it as a popup.
;; Test: tests/tag-complete-test.el.

(require 'cl-lib)
(require 'org)

(declare-function +node-types "+node-types")

(defvar +tag-complete--cache nil "(TIME . TAGS), TAGS as `+tag-complete-tags' returns them.")

(defun +tag-complete-tags ()
  "Alist TAG → times used in the vault, most used first, then the defined but unused.
One ripgrep pass (about 35 ms), trusted for a minute."
  (unless (and +tag-complete--cache
               (< (float-time (time-since (car +tag-complete--cache))) 60))
    (let ((counts (make-hash-table :test #'equal)) out)
      (with-temp-buffer
        (call-process (or (executable-find "rg") "rg") nil t nil
                      "--no-messages" "--no-filename" "--no-line-number" "--only-matching"
                      "--glob" "*.org" "--glob" "!**/archive/**"
                      "--glob" "!**/templates/**" "--glob" "!**/config/**"
                      "--replace" "$1"
                      "-e" "^(?:\\*+ |#\\+(?i:filetags):).*?(:[\\w@#%:]+:)[ \\t]*$"
                      (expand-file-name org-directory))
        (dolist (tag (split-string (buffer-string) "[:\n]+" t))
          (cl-incf (gethash tag counts 0))))
      (when (fboundp '+node-types)
        (dolist (tr (plist-get (+node-types) :trees))
          (dolist (c (plist-get (cdr tr) :tags))
            (unless (gethash (car c) counts) (puthash (car c) 0 counts)))))
      (maphash (lambda (tag n) (push (cons tag n) out)) counts)
      (setq +tag-complete--cache
            (cons (current-time)
                  (sort out (lambda (a b) (or (> (cdr a) (cdr b))
                                              (and (= (cdr a) (cdr b)) (string< (car a) (car b))))))))))
  (cdr +tag-complete--cache))

(defun +tag-complete--bounds ()
  "(BEG END OTHERS) of the tag at point, OTHERS the line's other tags; nil if not on one."
  (let* ((eol (line-end-position))
         (end (save-excursion (skip-chars-forward "[:alnum:]_@#%" eol) (point)))
         (beg (save-excursion (skip-chars-backward "[:alnum:]_@#%" (line-beginning-position)) (point)))
         (before (buffer-substring-no-properties (line-beginning-position) beg))
         (after (buffer-substring-no-properties end eol))
         (case-fold-search t))
    (when (and (string-match "\\`\\(?:\\*+ \\(?:.*[ \t]\\)?\\|#\\+filetags:[ \t]*\\)\\(:\\(?:[[:alnum:]_@#%]+:\\)*\\)\\'"
                             before)
               (string-match-p "\\`\\(?::[[:alnum:]_@#%:]*\\)?[ \t]*\\'" after))
      (list beg end (split-string (concat (match-string 1 before) after) "[: \t]+" t)))))

(defun +tag-complete-at-point ()
  "Vault tags for the tag at point, fuzzy-matched, the most used first.
Picking one closes it with a colon, so the next tag can be typed right away."
  (pcase (+tag-complete--bounds)
    (`(,beg ,end ,others)
     (let ((tags (cl-remove-if (lambda (c) (member (car c) others)) (+tag-complete-tags))))
       (list beg end
             (lambda (str pred action)
               (if (eq action 'metadata)
                   '(metadata (category . vault-tag) (display-sort-function . identity))
                 (complete-with-action action tags str pred)))
             :annotation-function (lambda (tag) (format " %d" (or (cdr (assoc tag tags)) 0)))
             :exit-function (lambda (_ status)
                              ;; company reports a pick as `exact'
                              (when (memq status '(finished exact))
                                (if (eq (char-after) ?:) (forward-char) (insert ":"))))
             ;; the first colon lists every tag; after a finished :tag: it takes a
             ;; letter, so RET there still ends the line
             :company-prefix-length (or (null others) (< beg (point))))))))

(defun +tag-complete-h ()
  "Offer vault tags in this buffer, ahead of org-roam's note titles."
  (add-hook 'completion-at-point-functions #'+tag-complete-at-point -90 t))

(provide '+tag-complete)
;;; +tag-complete.el ends here
