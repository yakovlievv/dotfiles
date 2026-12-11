;;; voice-note-test.el --- tests for +voice-note.el -*- lexical-binding: t; -*-
;;
;; emacs -Q --batch -l ~/dotfiles/emacs/tests/voice-note-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'org)
(require 'org-attach)
(defmacro map! (&rest _) nil)           ; Doom's keybinding macro
(load (expand-file-name "../+voice-note.el"
                        (file-name-directory (or load-file-name buffer-file-name)))
      nil t)

(ert-deftest voice-note-attach-file-links-and-symlinks ()
  (let* ((root (make-temp-file "vn-test-" t))
         (org-attach-id-dir (expand-file-name ".attach/" root))
         (org-id-locations-file (expand-file-name ".orgids" root))
         (voice-note-transcribe nil)
         (media (expand-file-name "20261211T143207--circle-ab12cd34.mp4" root))
         (note (expand-file-name "day.org" root)))
    (with-temp-file media (insert "not really a video"))
    (with-temp-file note (insert "* Thursday\n** 14:32\n** 15:00 later\n"))
    (with-current-buffer (find-file-noselect note)
      (goto-char (point-min))
      (re-search-forward "^\\*\\* 14:32")
      (should (equal (voice-note-attach-file media) (file-name-nondirectory media)))
      (save-buffer)
      (let ((text (buffer-string)))
        (should (string-match-p ":ID:" text))
        ;; the link is the first body line after the drawer, before the next heading
        (should (string-match-p ":END:\n\\[\\[attachment:20261211T143207--circle-ab12cd34.mp4\\]\\]\n\\*\\* 15:00" text)))
      (goto-char (point-min))
      (re-search-forward "^\\*\\* 14:32")
      (let ((linked (expand-file-name (file-name-nondirectory media) (org-attach-dir))))
        (should (string-prefix-p "../" (file-symlink-p linked)))
        (should (file-exists-p linked))
        (should (member (file-name-nondirectory media) (voice-note--audio-attachments))))
      (kill-buffer))
    (delete-directory root t)))

(ert-deftest voice-note-transcript-saves-a-clean-buffer ()
  (let* ((note (make-temp-file "vn-test-" nil ".org" "* Day\n** 14:32\nbody\n** 15:00\n")))
    (with-current-buffer (find-file-noselect note)
      (goto-char (point-min))
      (re-search-forward "^\\*\\* 14:32")
      (voice-note--insert-transcript (point-marker) "hello there")
      (should-not (buffer-modified-p))
      (kill-buffer))
    (with-temp-buffer
      (insert-file-contents note)
      (should (string-match-p "\\*\\* 14:32\nbody\n\\*\\*\\* Transcript\nhello there\n\\*\\* 15:00" (buffer-string))))
    (delete-file note)))

(ert-deftest voice-note-video-is-recognised ()
  (should (string-match-p voice-note--video-re "x.mp4"))
  (should-not (string-match-p voice-note--video-re "x.m4a"))
  (should-not (voice-note--whisper-readable-p "x.m4a"))
  (should (voice-note--whisper-readable-p "x.mp3")))
