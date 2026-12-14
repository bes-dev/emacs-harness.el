;;; emacs-harness-ui.el --- Adaptive panels and an offline UI lab -*- lexical-binding: t; -*-

;; Copyright 2026 Sergei Belousov
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Display policy, capability inspection and a working example for the UI
;; cookbook.  No agent, network connection or global binding is required.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'button)
(require 'subr-x)

(defun emacs-harness-ui-capabilities (&optional window)
  "Report capabilities for WINDOW, defaulting to the selected window.
The result describes this display, not all frames of a daemon."
  (let* ((win (or window (selected-window)))
         (frame (window-frame win))
         (graphic (display-graphic-p frame))
         (images (and graphic (display-images-p frame))))
    (with-selected-window win
      (list :backend (or (window-system frame) 'tty)
            :columns (window-body-width win) :rows (window-body-height win)
            :pixels (and graphic (cons (window-body-width win t)
                                       (window-body-height win t)))
            :colors (display-color-cells frame)
            :images (and images t)
            :svg (and images (image-type-available-p 'svg) t)
            :xwidgets (and graphic (featurep 'xwidget-internal))
            :mouse (and (display-mouse-p frame) t)
            :margins (window-margins win)
            :fringes (and graphic (window-fringes win))))))

(declare-function svg-create "svg" (width height &rest args))
(declare-function svg-rectangle "svg" (svg x y width height &rest args))
(declare-function svg-image "svg" (svg &rest props))

(defun emacs-harness-ui-meter (done total &optional window)
  "Return a small inline meter for DONE out of TOTAL in WINDOW.
The underlying string always contains both the bar and its label.
Build it outside redisplay, with a known positive TOTAL."
  (unless (and (integerp total) (> total 0)
               (integerp done) (<= 0 done total))
    (error "Expected an integer count between zero and a positive total"))
  (with-selected-window (or window (selected-window))
    (let* ((n (/ (* 8 done) total))
           (bar (concat "[" (make-string n ?#) (make-string (- 8 n) ?-) "]")))
      (when (and (display-graphic-p) (display-images-p)
                 (image-type-available-p 'svg) (require 'svg nil t))
        (condition-case nil
            (let* ((rgb (color-values (face-foreground 'default nil t)))
                   (ink (apply #'format "#%02x%02x%02x"
                               (mapcar (lambda (x) (/ x 257)) rgb)))
                   (width (* 8 (frame-char-width)))
                   (height (max 4 (/ (frame-char-height) 2)))
                   (svg (svg-create width height)))
              (svg-rectangle svg 0 0 width height :fill ink :opacity 0.18)
              (svg-rectangle svg 0 0 (/ (* width done) total) height :fill ink)
              (put-text-property 0 (length bar) 'display
                                 (svg-image svg :ascent 'center) bar))
          (error nil)))
      (concat bar (format " %d/%d" done total)))))

;;;###autoload
(defun emacs-harness-ui-inspect ()
  "Inspect the current display and window without starting the agent."
  (interactive)
  (let ((data (emacs-harness-ui-capabilities))
        (name (buffer-name))
        (meter (emacs-harness-ui-meter 3 5))
        (mode major-mode))
    (with-help-window "*Harness display*"
      (princ (format "Emacs %s   %s   %s\n\n" emacs-version name mode))
      (while data
        (princ (format "%-15s %S\n" (pop data) (pop data))))
      (with-current-buffer standard-output
        (insert "\nSample meter   " meter "\n"))
      (princ "\nCapabilities are local to the inspected display.\n")
      (princ "Pixel dimensions exclude window decorations.\n"))))

(defun emacs-harness-ui-line (width primary &rest extras)
  "Fit PRIMARY and whole optional EXTRAS within WIDTH columns.
Return plain text.  Use `emacs-harness-ui-format' in a mode line."
  (let ((line (truncate-string-to-width primary (max 0 width) nil nil
                                        (and (> width 1) "…"))))
    (dolist (part extras line)
      (when (and part (not (string-empty-p part))
                 (<= (+ (string-width line) 3 (string-width part)) width))
        (setq line (concat line " · " part))))))

(defun emacs-harness-ui-format (line)
  "Quote percent signs in LINE for use as a mode line format string."
  (string-replace "%" "%%" line))

(defun emacs-harness-ui--side (buffer alist)
  "Try a free side slot for BUFFER using ALIST without replacing a neighbor."
  (let* ((side (alist-get 'side alist))
         (windows (window-list nil 'no-minibuffer))
         (used (cl-loop for w in windows
                        when (eq side (window-parameter w 'window-side))
                        collect (window-parameter w 'window-slot)))
         (limit (nth (cl-position side '(left top right bottom)) window-sides-slots))
         (slot (cl-loop for n from 0 unless (memq n used) return n)))
    (when (and (or (null limit) (< (length used) limit))
               (or (null used)
                   (if (memq side '(left right))
                       (>= (window-body-height) 18)
                     (>= (window-body-width) 96))))
      (display-buffer-in-side-window buffer (cons (cons 'slot slot) alist)))))

(defface emacs-harness-ui-heading '((t :inherit font-lock-keyword-face :weight bold))
  "Section headings for action panels and previews." :group 'emacs)

(defun emacs-harness-ui-trail (&rest items)
  "Fit the most specific end of ITEMS into the current window."
  (let* ((width (max 1 (- (window-body-width) 3)))
         (items (delq nil items))
         (text (mapconcat #'identity items " › ")))
    (while (and (cdr items) (> (string-width text) width))
      (setq items (cdr items) text (concat "… › " (string-join items " › "))))
    (emacs-harness-ui-format (concat " " (truncate-string-to-width text width nil nil "…")))))

(defun emacs-harness-ui-preview (title body)
  "Present BODY under TITLE in a temporary read-only view with q to return."
  (let* ((win (selected-window)) (source (window-buffer win))
         (origin (buffer-name source)) (preview (generate-new-buffer "*Harness preview*")))
    (with-current-buffer preview
      (insert (substring-no-properties body))
      (goto-char (point-min))
      (special-mode)
      (visual-line-mode 1)
      (setq-local header-line-format
                  `(:eval (emacs-harness-ui-trail ,origin ,title "q back")))
      (use-local-map (copy-keymap (current-local-map)))
      (let ((close (lambda () (interactive)
                     (quit-window t)
                     (when (and (window-live-p win) (eq source (window-buffer win)))
                       (select-window win)))))
        (dolist (key '("q" "C-g" "<escape>")) (local-set-key (kbd key) close))))
    (let ((win (emacs-harness-ui-display preview :width 56 :height 13 :reserve 54)))
      (if (window-live-p win) (select-window win) (pop-to-buffer-same-window preview)))))

(defun emacs-harness-ui-panel-plan (window width height reserve side)
  "Choose SIDE, bottom or nil using WINDOW, WIDTH, HEIGHT and RESERVE."
  (let ((cols (window-body-width window)) (rows (window-body-height window)))
    (cond ((and (>= cols (+ reserve width 2)) (>= rows 12)) side)
          ((>= rows (+ height 7)) 'bottom)
          ((and (>= rows 13) (>= cols 40)) 'bottom))))

(cl-defun emacs-harness-ui-display (buffer &key (width 44) (height 11) (reserve 72) (side 'right))
  "Display BUFFER without selecting it, following user display rules.
Prefer WIDTH columns on SIDE (left or right) when RESERVE columns can remain in
the selected source.  Otherwise request HEIGHT rows below.  Sizes are
hints.  Return the actual window or nil."
  (let* ((room (emacs-harness-ui-panel-plan (selected-window) width height reserve side))
         (wide (memq room '(left right)))
         (height (min height (max 4 (- (window-body-height) 7)))))
    (display-buffer
     buffer
     `((display-buffer-reuse-window
        ,@(when room '(emacs-harness-ui--side))
        display-buffer-pop-up-window)
       (reusable-frames . nil)
       (side . ,(if wide side 'bottom))
       ,(if wide (cons 'window-width width) (cons 'window-height height))))))

(defvar-local emacs-harness-ui--pending nil "Pending presentation timer.")
(defvar-local emacs-harness-ui--render nil "Latest presentation function.")

(defun emacs-harness-ui-cancel-refresh ()
  "Cancel the pending presentation callback in the current buffer."
  (when emacs-harness-ui--pending (cancel-timer emacs-harness-ui--pending))
  (setq emacs-harness-ui--pending nil emacs-harness-ui--render nil))

(defun emacs-harness-ui-request-refresh (render &optional delay)
  "Run the latest RENDER once in this buffer after DELAY seconds.
Use one presentation queue per view.  A burst does not delay the
original deadline.  Update application state before calling this."
  (setq emacs-harness-ui--render render)
  (unless emacs-harness-ui--pending
    (add-hook 'kill-buffer-hook #'emacs-harness-ui-cancel-refresh nil t)
    (add-hook 'change-major-mode-hook #'emacs-harness-ui-cancel-refresh nil t)
    (let ((buf (current-buffer)) ticket)
      (setq ticket
            (run-at-time
             (or delay 0.05) nil
             (lambda ()
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (when (eq ticket emacs-harness-ui--pending)
                     (let ((fn emacs-harness-ui--render))
                       (setq emacs-harness-ui--pending nil emacs-harness-ui--render nil)
                       (funcall fn))))))))
      (setq emacs-harness-ui--pending ticket))))

;;;; Ownership of asynchronous reads and presentation windows

(defvar-local emacs-harness-ui--read-ticket nil "Current cancellable view read.")

(defun emacs-harness-ui-cancel-read ()
  "Revoke the pending read before requesting cancellation."
  (interactive)
  (let ((ticket emacs-harness-ui--read-ticket))
    (setq emacs-harness-ui--read-ticket nil)
    (when (functionp (cdr ticket)) (funcall (cdr ticket)))))

(defun emacs-harness-ui-read-latest (start deliver)
  "Run START with a completion callback, replacing the current view read.
START returns a cancel function or nil.  DELIVER receives the callback
arguments once, in the originating buffer, if it still owns the request.
Use only for reads.  Changing modes or killing the view cancels the read."
  (emacs-harness-ui-cancel-read)
  (add-hook 'kill-buffer-hook #'emacs-harness-ui-cancel-read nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-ui-cancel-read nil t)
  (let ((view (current-buffer)) (ticket (cons 'pending nil)))
    (setq emacs-harness-ui--read-ticket ticket)
    (condition-case err
        (setcdr ticket
                (funcall start
                         (lambda (&rest args)
                           (when (buffer-live-p view)
                             (with-current-buffer view
                               (when (eq ticket emacs-harness-ui--read-ticket)
                                 (setq emacs-harness-ui--read-ticket nil)
                                 (apply deliver args)))))))
      ((error quit)
       (when (eq ticket emacs-harness-ui--read-ticket)
         (setq emacs-harness-ui--read-ticket nil))
       (signal (car err) (cdr err))))))

(defun emacs-harness-ui-main-window ()
  "Return the current normal window or the largest usable one on this frame."
  (let ((usable (seq-filter
                 (lambda (w)
                   (not (or (window-dedicated-p w) (window-parameter w 'window-side)
                            (window-parameter w 'no-other-window))))
                 (window-list nil 'no-minibuffer))))
    (or (car (memq (selected-window) usable))
        (car (sort usable (lambda (a b) (> (* (window-body-width a) (window-body-height a))
                                          (* (window-body-width b) (window-body-height b))))))
        (user-error "No ordinary workspace window"))))

(declare-function emacs-harness-process "emacs-harness" (command callback))

(defvar-local emacs-harness-ui--output-view nil "Whether Harness owns this output buffer.")

(defun emacs-harness-ui-process-view (title directory command &optional mode)
  "Display read-only output of COMMAND in DIRECTORY under TITLE.
Use MODE on success.  COMMAND must be a trusted, finite read-only argv.
Closing or reusing the buffer revokes late responses."
  (require 'emacs-harness)
  (let* ((existing (get-buffer title))
         (view (if (and existing (or (buffer-modified-p existing)
                                     (not (buffer-local-value 'emacs-harness-ui--output-view existing))))
                   (generate-new-buffer title)
                 (get-buffer-create title))))
    (select-window (emacs-harness-ui-main-window))
    (pop-to-buffer-same-window view)
    (special-mode)
    (setq-local emacs-harness-ui--output-view t)
    (setq default-directory (file-name-as-directory directory))
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert "Loading…\n"))
    (emacs-harness-ui-read-latest
     (lambda (done) (emacs-harness-process command done))
     (lambda (status text)
       (let ((inhibit-read-only t))
         (erase-buffer)
         (insert (if (string-empty-p text) "No recorded changes" text))
         (goto-char (point-min))
         (when (and (zerop status) mode) (funcall mode))
         (setq-local emacs-harness-ui--output-view t)
         (setq buffer-read-only t)
         (set-buffer-modified-p nil))))
    view))


;;;; Keyboard affordances shared by editor views

(defvar-local emacs-harness-ui-actions nil
  "Function returning applicable (LABEL . COMMAND) pairs for this point.")

(defvar-local emacs-harness-ui-action-functions nil
  "Additional functions returning lists of (LABEL . COMMAND) pairs.
Use a buffer-local hook for optional integrations with a host view.")

(defvar-local emacs-harness-ui-target nil
  "Optional function returning the stable ID of the current menu target.")

(defcustom emacs-harness-ui-show-actions t
  "Show candidates immediately with standard minibuffer completion."
  :type 'boolean :group 'emacs)

(defun emacs-harness-ui-available ()
  "Collect available commands for the current context without invoking them."
  (let (entries)
    (dolist (fn (cons emacs-harness-ui-actions emacs-harness-ui-action-functions))
      (when (functionp fn)
        (dolist (entry (funcall fn))
          (when (and (commandp (cdr entry)) (not (assoc (car entry) entries)))
            (push entry entries)))))
    (when (and buffer-read-only (eq (key-binding "?") #'emacs-harness-ui-choose))
      (dolist (item '(("n" . "Next item") ("p" . "Previous item") ("TAB" . "Toggle details")))
        (let ((cmd (key-binding (kbd (car item)))))
          (when (and (commandp cmd) (not (rassq cmd entries))
                     (not (memq cmd '(self-insert-command indent-for-tab-command))))
            (push (cons (cdr item) cmd) entries)))))
    (nreverse entries)))

(defun emacs-harness-ui--read (prompt actions keys)
  "Read one of ACTIONS using PROMPT, displaying KEYS beside candidates."
  (unless actions (user-error "No actions here"))
  (let ((completion-extra-properties
         (list :annotation-function
               (lambda (name)
                 (when-let* ((key (cdr (assoc name keys))))
                   (propertize (concat "  " key) 'face 'help-key-binding))))))
    (minibuffer-with-setup-hook
        (lambda ()
          (when (and emacs-harness-ui-show-actions
                     (eq completing-read-function 'completing-read-default)
                     (not (bound-and-true-p vertico-mode))
                     (not (bound-and-true-p icomplete-mode)))
            (minibuffer-completion-help)))
      (completing-read prompt actions nil t))))

(defcustom emacs-harness-ui-menu-style 'panel
  "Use a keyboard panel or the current completion frontend for actions."
  :type '(choice (const panel) (const completion)) :group 'emacs)

(defvar-local emacs-harness-ui-sections nil
  "Optional list of (HEADING COMMAND...) groups for the action panel.")
(defvar-local emacs-harness-ui--return nil "Function restoring the origin of a panel.")
(defvar-local emacs-harness-ui--positions nil "Positions of selectable commands.")
(defvar-local emacs-harness-ui--cursor nil "Highlight for the selected command.")

(defun emacs-harness-ui--select (pos)
  "Select the command at POS in the keyboard panel."
  (goto-char pos)
  (setq mode-line-format
        (emacs-harness-ui-line
         (max 1 (1- (window-body-width)))
         (format " %d/%d" (1+ (cl-position pos emacs-harness-ui--positions))
                 (length emacs-harness-ui--positions))
         "RET run" "q back" "TAB next" "/ search" "M-n/p group"))
  (move-overlay emacs-harness-ui--cursor pos
                (next-single-property-change pos 'harness-action nil (point-max))))

(defun emacs-harness-ui--step (step)
  "Move STEP items inside the command panel."
  (let* ((items emacs-harness-ui--positions)
         (index (or (cl-position (overlay-start emacs-harness-ui--cursor) items) 0)))
    (emacs-harness-ui--select (nth (mod (+ index step) (length items)) items))))

(defun emacs-harness-ui--vertical (direction)
  "Move in DIRECTION to the nearest command on the next populated row."
  (let* ((column (current-column))
         (items emacs-harness-ui--positions)
         (rows (seq-group-by (lambda (pos) (line-number-at-pos pos)) items))
         (index (or (cl-position (line-number-at-pos) rows :key #'car) 0))
         (row (cdr (nth (mod (+ index direction) (length rows)) rows))))
    (emacs-harness-ui--select
     (car (sort (copy-sequence row)
                (lambda (a b)
                  (< (save-excursion (goto-char a) (abs (- (current-column) column)))
                     (save-excursion (goto-char b) (abs (- (current-column) column))))))))))

(defun emacs-harness-ui--close ()
  "Leave the command panel."
  (interactive)
  (funcall emacs-harness-ui--return nil))

(defun emacs-harness-ui--accept ()
  "Invoke the selected action in its original window."
  (interactive)
  (funcall emacs-harness-ui--return
           (get-text-property (overlay-start emacs-harness-ui--cursor) 'harness-action)))

(define-derived-mode emacs-harness-ui-menu-mode special-mode "Actions"
  "Choose an action with a shortcut, the arrows and Return, or slash."
  (setq-local truncate-lines t cursor-type nil display-line-numbers nil
              mode-line-format " / search   TAB next   RET run   C-g cancel")
  (setq emacs-harness-ui--cursor (make-overlay (point-min) (point-min)))
  (overlay-put emacs-harness-ui--cursor 'face 'highlight))

(defun emacs-harness-ui--layout (groups keys width)
  "Render GROUPS and KEYS in as many columns as fit WIDTH."
  (let* ((longest (cl-loop for (name . key) in keys
                           maximize (+ 5 (string-width name) (string-width (or key "")))))
         (cols (max 1 (min 3 (/ width (max 28 (or longest 28))))))
         (size (/ width cols))
         (inhibit-read-only t))
    (dolist (group groups)
      (insert (propertize (concat " " (car group) "\n") 'face 'emacs-harness-ui-heading 'harness-section (car group)))
      (let ((i 0))
        (dolist (name (cdr group))
          (let* ((key (or (cdr (assoc name keys)) "·"))
                 (reserved (member key '("TAB" "RET" "C-n" "C-p" "M-n" "M-p" "q" "/" "<down>" "<up>")))
                 (cell (concat "  " (propertize key 'face (if reserved 'shadow 'help-key-binding))
                               "  " name))
                 (start (point)))
            (push start emacs-harness-ui--positions)
            (insert cell)
            (put-text-property start (point) 'harness-action name)
            (if (zerop (mod (cl-incf i) cols)) (insert "\n")
              (insert (make-string (max 1 (- size (string-width cell))) ?\s)))))
        (unless (bolp) (insert "\n"))))
    (when (> (or longest 0) width) (setq truncate-lines nil))
    (setq emacs-harness-ui--positions (nreverse emacs-harness-ui--positions))
    (emacs-harness-ui--select (car emacs-harness-ui--positions))
    (set-buffer-modified-p nil)))

(defun emacs-harness-ui--pick (prompt actions keys bindings run &optional sections)
  "Offer ACTIONS using PROMPT, KEYS and live BINDINGS, then call RUN.
Optional SECTIONS groups commands.  The panel does not enter a read loop."
  (unless actions (user-error "No actions here"))
  (if (or current-prefix-arg (eq emacs-harness-ui-menu-style 'completion))
      (funcall run (emacs-harness-ui--read prompt actions keys))
    (let* ((origin (current-buffer)) (window (selected-window))
           (start (copy-marker (window-start window)))
           (panel (generate-new-buffer "*Harness actions*"))
           (remaining (mapcar #'car actions)) groups
           (win (display-buffer
                 panel '((emacs-harness-ui--side display-buffer-pop-up-window)
                         (side . bottom) (slot . 20) (window-height . 0.4)))))
      (unless (window-live-p win)
        (kill-buffer panel)
        (user-error "No room for actions.  Use a prefix argument for completion"))
      (dolist (section sections)
        (let ((names (cl-loop for (name . cmd) in actions
                              when (and (member name remaining)
                                        (memq (if (and (consp cmd) (not (functionp cmd))) (car cmd) cmd) (cdr section)))
                              collect name)))
          (when names
            (push (cons (car section) names) groups)
            (setq remaining (seq-difference remaining names #'equal)))))
      (when remaining (push (cons (if groups "More" "Commands") remaining) groups))
      (select-window win)
      (with-current-buffer panel
        (emacs-harness-ui-menu-mode)
        (setq header-line-format (emacs-harness-ui-format
                                  (format " %s%d · M-n/p group · / search · q back" prompt (length actions))))
        (setq emacs-harness-ui--return
              (lambda (name)
                (when (and (window-live-p win) (eq panel (window-buffer win)))
                  (quit-window t win))
                (when (buffer-live-p panel) (kill-buffer panel))
                (unless (and (window-live-p window) (eq origin (window-buffer window)))
                  (user-error "Original view closed"))
                (select-window window)
                (when (eq (marker-buffer start) origin)
                  (set-window-start window start t))
                (set-marker start nil)
                (when name
                  (with-current-buffer origin
                    (funcall run (if (eq name 'search)
                                     (emacs-harness-ui--read prompt actions keys) name))))))
        (let ((map (make-sparse-keymap)))
          (set-keymap-parent map emacs-harness-ui-menu-mode-map)
          (dolist (binding bindings)
            (let ((name (car binding)) (key (cdr binding)))
              (when (and key (> (length key) 0))
                (define-key map key (lambda () (interactive)
                                      (funcall emacs-harness-ui--return name))))))
          (dolist (key '("C-g" "q" "<escape>"))
            (define-key map (kbd key) #'emacs-harness-ui--close))
          (dolist (key '("TAB" "<down>" "<right>" "C-n"))
            (define-key map (kbd key) (lambda () (interactive) (emacs-harness-ui--step 1))))
          (dolist (key '("<backtab>" "<up>" "<left>" "C-p"))
            (define-key map (kbd key) (lambda () (interactive) (emacs-harness-ui--step -1))))
          (define-key map (kbd "<down>") (lambda () (interactive) (emacs-harness-ui--vertical 1)))
          (define-key map (kbd "<up>") (lambda () (interactive) (emacs-harness-ui--vertical -1)))
          (dolist (key '("M-n" "M-p"))
            (let ((step (if (equal key "M-n") 1 -1)))
              (define-key map (kbd key)
                          (lambda () (interactive)
                            (let* ((firsts (cl-remove-if-not
                                            (lambda (pos)
                                              (save-excursion
                                                (goto-char pos)
                                                (and (= (current-column) 0)
                                                     (get-text-property (line-beginning-position 0)
                                                                        'harness-section))))
                                            emacs-harness-ui--positions))
                                   (idx (1- (cl-count-if (lambda (pos) (<= pos (point))) firsts))))
                              (when firsts
                                (emacs-harness-ui--select
                                 (nth (mod (+ idx step) (length firsts)) firsts))))))))
          (define-key map (kbd "RET") #'emacs-harness-ui--accept)
          (define-key map "/" (lambda () (interactive) (funcall emacs-harness-ui--return 'search)))
          (use-local-map map))
        (emacs-harness-ui--layout (nreverse groups) keys (max 1 (1- (window-body-width win))))
        (when (eq (window-parameter win 'window-side) 'bottom)
          (fit-window-to-buffer win (max 5 (floor (* 0.62 (frame-height)))) 5))))))

(defun emacs-harness-ui-choose ()
  "Show context actions.  With a prefix argument use completion directly."
  (interactive)
  (let* ((origin (current-buffer))
         (target (and emacs-harness-ui-target (funcall emacs-harness-ui-target)))
         (actions (emacs-harness-ui-available))
         (bindings (mapcar (lambda (item)
                             (cons (car item) (where-is-internal (cdr item) nil t)))
                           actions))
         (keys (mapcar (lambda (item)
                         (cons (car item) (and (cdr item) (key-description (cdr item)))))
                       bindings)))
    (emacs-harness-ui--pick
     (concat (format-mode-line mode-name) " actions: ") actions keys bindings
     (lambda (choice)
       (when-let* ((command (cdr (assoc choice actions))))
         (unless (and (eq origin (current-buffer))
                      (equal target (and emacs-harness-ui-target (funcall emacs-harness-ui-target)))
                      (eq command (cdr (assoc choice (emacs-harness-ui-available)))))
           (user-error "Selection changed.  Open actions again"))
         (setq this-command command)
         (call-interactively command)))
     emacs-harness-ui-sections)))

(defun emacs-harness-ui-prefix-menu (map title labels &optional sections)
  "Show TITLE and direct commands in prefix MAP, using command LABELS.
Group entries under SECTIONS when provided.
Read the map on demand to include new bindings.  Preserve numeric events
for registers and direct jumps.  Nested keymaps keep their own menus."
  (let ((origin (current-buffer)) groups actions keys)
    (map-keymap
     (lambda (event _definition)
       (let ((cmd (lookup-key map (vector event))))
         (when (and (not (eq event ??)) (symbolp cmd) (commandp cmd) (not (keymapp cmd)))
           (push event (alist-get cmd groups)))))
     map)
    (dolist (group groups)
      (let* ((cmd (car group))
             (events (cdr group))
             (label (or (cdr (assq cmd labels))
                        (capitalize (string-replace "-" " " (symbol-name cmd)))))
             (shortcuts (mapconcat (lambda (e) (key-description (vector e))) events " "))
             (name (if (assoc label actions) (concat label " (" shortcuts ")") label)))
        (push (list name cmd events) actions)
        (push (cons name shortcuts) keys)))
    (setq actions (sort actions (lambda (a b) (string-lessp (car a) (car b)))))
    (emacs-harness-ui--pick
     (concat title ": ") actions keys
     (cl-loop for (name _ events) in actions
              append (mapcar (lambda (event) (cons name (vector event))) events))
     (lambda (choice)
       (let* ((item (assoc choice actions)) (events (nth 2 item)) (cmd (cadr item)))
         (when cmd
           (let ((last-command-event
                  (cond ((memq last-command-event events) last-command-event)
                        ((and (cdr events) (cl-every (lambda (e) (and (characterp e) (<= ?0 e ?9))) events))
                         (read-char-choice (concat choice " [" (cdr (assoc choice keys)) "]: ") events))
                        (t (car events)))))
             (unless (and (eq origin (current-buffer))
                          (eq (lookup-key map (vector last-command-event)) cmd))
               (user-error "Binding changed.  Reopen the menu"))
             (setq this-command cmd)
             (call-interactively cmd)))))
     sections)))

(defun emacs-harness-ui-prefix (map title labels &optional sections)
  "Give MAP a searchable question-mark menu named TITLE with command LABELS.
Use optional SECTIONS to group related commands.
Use native named bindings so which-key can display them when enabled.
LABELS is an alist keyed by command symbols.  No global keys are installed."
  (let (named)
    (map-keymap (lambda (event cmd)
                  (when-let* ((label (cdr (assq cmd labels))))
                    (push (list event label cmd) named)))
                map)
    (pcase-dolist (`(,event ,label ,cmd) named)
      (define-key map (vector event) (cons label cmd))))
  (define-key map "?"
              (cons (concat title " actions")
                    (lambda () (interactive)
                      (emacs-harness-ui-prefix-menu map title labels sections))))
  map)

(declare-function tabulated-list-get-id "tabulated-list" (&optional pos))

(defun emacs-harness-ui-page (rows page size)
  "Return (VISIBLE PAGE COUNT) for ROWS, clamping PAGE to a valid SIZE slice."
  (let* ((count (max 1 (ceiling (length rows) size)))
         (page (max 0 (min page (1- count)))))
    (list (seq-take (nthcdr (* page size) rows) size) page count)))

(defun emacs-harness-ui-next-row (&optional count)
  "Move COUNT records in a table without landing on its trailing empty line."
  (interactive "p")
  (let ((step (if (< (or count 1) 0) -1 1)))
    (dotimes (_ (abs (or count 1)))
      (let ((start (point)))
        (while (and (zerop (forward-line step)) (not (eobp))
                    (not (tabulated-list-get-id))))
        (unless (tabulated-list-get-id) (goto-char start))))))

(defun emacs-harness-ui-previous-row (&optional count)
  "Move COUNT records backward."
  (interactive "p")
  (emacs-harness-ui-next-row (- (or count 1))))

(defun emacs-harness-ui-list-keys (map next previous)
  "Install row navigation and contextual help in read-only MAP.
NEXT and PREVIOUS move by logical items.  Never use this on a text field."
  (dolist (key '("n" "C-n" "<down>")) (define-key map (kbd key) next))
  (dolist (key '("p" "C-p" "<up>")) (define-key map (kbd key) previous))
  (dolist (key '("?" "C-c ?")) (define-key map (kbd key) #'emacs-harness-ui-choose))
  map)

;;;; Cooperative search over live buffer ranges

(defun emacs-harness-ui-scan (sources query done)
  "Search SOURCES for literal QUERY without monopolizing the editor.
Each source is (BUFFER START END), with a fixed snapshot of the bounds.
Return a cancel function.  Call DONE with up to 200 hits and a limit flag.
Each hit contains a live marker and a short plain-text preview."
  (when (or (string-blank-p query) (> (length query) 512))
    (user-error "Enter between 1 and 512 characters"))
  (let ((queue (copy-tree sources)) hits timer cancelled (count 0))
    (cl-labels
        ((slice ()
           (unless cancelled
             (let ((until (+ (float-time) 0.003)))
               (while (and queue (< count 200) (< (float-time) until))
                 (pcase-let ((`(,buffer ,beg ,end) (car queue)))
                   (if (not (buffer-live-p buffer)) (pop queue)
                     (with-current-buffer buffer
                       (save-excursion
                         (save-match-data
                           (let* ((case-fold-search t)
                                  (stop (min end (point-max)))
                                  (limit (min stop (+ beg 32768))))
                             (goto-char (max (point-min) beg))
                             (if (and (< (point) limit)
                                      (search-forward query limit t))
                                 (let ((start (- (point) (length query))))
                                   (push (list (copy-marker start)
                                               (replace-regexp-in-string
                                                "[\r\n\t]+" " "
                                                (buffer-substring-no-properties
                                                 (max (point-min) (- start 36))
                                                 (min stop (+ (point) 90))))) hits)
                                   (cl-incf count)
                                   (setcar (cdar queue) (point)))
                               (if (>= limit stop) (pop queue)
                                 (setcar (cdar queue) (- (1+ limit) (length query))))))))))))
               (if (and queue (< count 200))
                   (setq timer (run-at-time 0.005 nil #'slice))
                 (funcall done (nreverse hits) (and queue t)))))))
      (setq timer (run-at-time 0 nil #'slice))
      (lambda () (setq cancelled t) (when timer (cancel-timer timer))))))


;;;; A single writable suffix below a protected history

(defvar-local emacs-harness-ui--input nil "Boundary of the editable suffix.")
(defvar-local emacs-harness-ui--editor nil "Expanded draft owned by this view.")

(defun emacs-harness-ui--guard (beg _end)
  "Protect all text before the composer starting at BEG."
  (when (and (not inhibit-read-only) emacs-harness-ui--input
             (marker-buffer emacs-harness-ui--input) (< beg emacs-harness-ui--input))
    (user-error "Read-only history.  Use C-c C-j for the draft")))

(defun emacs-harness-ui-input (marker)
  "Limit manual edits to text starting at MARKER, or remove the guard for nil."
  (unless (eq marker emacs-harness-ui--input)
    (setq emacs-harness-ui--editor nil))
  (setq emacs-harness-ui--input marker)
  (if marker
      (add-hook 'before-change-functions #'emacs-harness-ui--guard nil t)
    (remove-hook 'before-change-functions #'emacs-harness-ui--guard t)))

(defun emacs-harness-ui-home ()
  "Move to the start of this line without crossing the draft boundary."
  (interactive)
  (let ((in-input (and emacs-harness-ui--input (>= (point) emacs-harness-ui--input))))
    (beginning-of-line)
    (when (and in-input (< (point) emacs-harness-ui--input))
      (goto-char emacs-harness-ui--input))))

(defun emacs-harness-ui-prompt (label)
  "Return a protected prompt with a divider identifying LABEL."
  (concat (propertize (concat "\n── " label " ")
                      'face 'font-lock-keyword-face)
          (propertize " " 'display '(space :align-to (- right 1))
                      'face '(:inherit shadow :strike-through t))
          (propertize "\n❯ " 'face 'minibuffer-prompt)))

(defvar-local emacs-harness-ui--commit nil "Apply the current expanded draft locally.")

(defun emacs-harness-ui-finish-draft ()
  "Put the edited text back in its original field without sending it."
  (interactive)
  (funcall emacs-harness-ui--commit (buffer-substring-no-properties (point-min) (point-max)))
  (set-buffer-modified-p nil)
  (quit-window t))

(defvar emacs-harness-ui-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'emacs-harness-ui-finish-draft)
    (define-key map (kbd "C-c C-k") #'quit-window)
    (define-key map (kbd "C-c ?") #'emacs-harness-ui-choose)
    map)
  "Local editing keys for expanded drafts.")

(define-derived-mode emacs-harness-ui-compose-mode text-mode "Draft"
  "Write longer messages in an independent text buffer."
  (visual-line-mode 1)
  (setq-local header-line-format " Draft  ·  Return adds a line"
              mode-line-format
              '(:eval (emacs-harness-ui-hints
                       (max 1 (- (window-body-width) 3)) "C-c ?"
                       '("C-c C-c return to input" "C-c C-k hide")))
              emacs-harness-ui-actions
              (lambda () '(("Return to input" . emacs-harness-ui-finish-draft)
                           ("Hide draft" . quit-window)))))

(defun emacs-harness-ui-compose-window (buffer)
  "Select an editor for BUFFER beneath the current view if space permits."
  (let ((win (display-buffer
              buffer '((display-buffer-reuse-window display-buffer-below-selected
                                                    display-buffer-pop-up-window)
                       (window-height . 8)))))
    (unless (window-live-p win) (user-error "No room for an editor"))
    (select-window win)))

(defun emacs-harness-ui-expand-draft ()
  "Expand the current input into a separate editor without submitting."
  (interactive)
  (unless emacs-harness-ui--input (user-error "Open an input field first"))
  (let* ((origin (current-buffer)) (boundary emacs-harness-ui--input)
         (base (buffer-substring-no-properties boundary (point-max))))
    (unless (buffer-live-p emacs-harness-ui--editor)
      (setq emacs-harness-ui--editor
            (generate-new-buffer (format "*Draft · %s*" (buffer-name))))
      (with-current-buffer emacs-harness-ui--editor
        (emacs-harness-ui-compose-mode)
        (insert base)
        (set-buffer-modified-p nil)
        (setq emacs-harness-ui--commit
              (lambda (text)
                (unless (buffer-live-p origin) (user-error "Original conversation closed"))
                (with-current-buffer origin
                  (unless (and (eq boundary emacs-harness-ui--input)
                               (equal base (buffer-substring-no-properties boundary (point-max))))
                    (user-error "Original input changed.  Your draft remains here"))
                  (atomic-change-group
                    (delete-region boundary (point-max))
                    (goto-char boundary)
                    (insert text)))))))
    (emacs-harness-ui-compose-window emacs-harness-ui--editor)))

(defun emacs-harness-ui-hints (width menu labels)
  "Fit complete LABELS and an explicit MENU hint in WIDTH columns."
  (let* ((width (max 0 width))
         (all (concat " " menu " actions" (when labels (concat " · " (string-join labels " · "))))))
    (if (<= (string-width all) width) all
      (let ((result (concat " " menu " more"))
            (left (length labels)))
        (while (and labels
                    (<= (+ (string-width result) 3 (string-width (car labels))
                           (string-width (format " +%d" (1- left)))) width))
          (setq result (concat result " · " (pop labels)) left (1- left)))
        (let ((full (if (zerop left) result (concat result (format " +%d" left)))))
          (if (<= (string-width full) width) full
            (truncate-string-to-width (if (zerop left) menu (concat menu " +" (number-to-string left))) width)))))))


(defun emacs-harness-ui-bar (entries)
  "Build an adaptive mode line from ENTRIES of (KEY LABEL COMMAND).
Resolve key sequences once.  Drop shadowed hints and fit whole labels to
the current window.  Return a mode line format suitable for local use."
  (let ((parts (mapcar (lambda (item)
                         (list (kbd (car item)) (nth 2 item)
                               (concat (car item) " " (cadr item)))) entries)))
    (list :eval
          (list 'emacs-harness-ui--bar (list 'quote parts)))))

(defun emacs-harness-ui--bar (parts)
  "Return visible hints from precomputed PARTS without scanning keymaps."
  (let ((labels (cl-loop for (key cmd label) in parts
                         when (eq (key-binding key) cmd) collect label)))
    (when labels
      (emacs-harness-ui-format
       (emacs-harness-ui-hints (max 1 (- (window-body-width) 3))
                               (if (eq (key-binding "?") #'emacs-harness-ui-choose) "?" "C-c ?")
                               (remove "? actions" labels))))))

(defun emacs-harness-ui-output (function)
  "Run FUNCTION to edit only the prefix before a writable draft.
Keep ordinary Emacs undo entries relative to the draft as output grows
or shrinks.  Use only where every user edit is in the suffix."
  (let ((before (buffer-size)))
    (unwind-protect
        (let ((buffer-undo-list t) (inhibit-read-only t))
          (funcall function))
      (when (and (consp buffer-undo-list) (/= before (buffer-size)))
        ;; Preserve the cons cells used by pending-undo-list and undo-redo.
        (let ((tail buffer-undo-list)
              (delta (list (cons 0 (- before (buffer-size))))))
          (while (consp tail)
            (when (car tail)
              (setcar tail (undo-adjust-elt (car tail) delta)))
            (setq tail (cdr tail))))))))

;;;; Offline lab

(defconst emacs-harness-ui--topics
  '(("Display a panel" "Side Windows"
     "Try a narrow frame. Reopen this lab to compare bottom and right placement. Press q to return.")
    ("Keep the reading position" "Window Point"
     "Press g, then read another section. Updates change the status without moving point.")
    ("Make actions discoverable" "Buttons"
     "The title is a real text button. RET or mouse-2 toggles its details. Press i for Info.")
    ("Keep the text useful" "Display Property"
     "Use C-s or copy a title. The words are real text. Only their appearance depends on the theme.")
    ("Batch updates" "Timers"
     "Press g to schedule a simulated burst. Press x before it ends. No agent or files are involved."))
  "Title, manual node and experiment for each row.")

(defvar-local emacs-harness-ui--expanded nil "Open row numbers.")
(defvar-local emacs-harness-ui--run nil "Active simulation timer.")
(defvar-local emacs-harness-ui--count 0 "Simulated events delivered.")
(defvar-local emacs-harness-ui--paints 0 "Number of simulated UI refreshes.")
(defvar-local emacs-harness-ui--status "Ready" "Cached single-line status.")

(defun emacs-harness-ui--header ()
  "Compose a bounded header from cached strings."
  (emacs-harness-ui-format
   (emacs-harness-ui-line (1- (window-body-width))
                          (concat " " emacs-harness-ui--status)
                          "UI lab" "offline")))

(defun emacs-harness-ui--keys ()
  "Return actions that fit the current view."
  (emacs-harness-ui-format
   (emacs-harness-ui-line (1- (window-body-width))
                          (if emacs-harness-ui--run " x stop   q close" " g run   q close")
                          "n/p" "RET fold" "i info" "?")))

(defun emacs-harness-ui--row ()
  "Return the current row index."
  (or (get-text-property (point) 'emacs-harness-row)
      (and (eobp) (1- (length emacs-harness-ui--topics)))
      (user-error "Move to a section first")))

(defun emacs-harness-ui--go (row)
  "Go to the title for ROW."
  (when-let* ((pos (text-property-any (point-min) (point-max)
                                      'emacs-harness-row row)))
    (goto-char pos)
    (forward-button 1)))

(defun emacs-harness-ui--draw (row)
  "Build the small read-only lab and focus ROW after an explicit command."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (cl-loop for (title _node detail) in emacs-harness-ui--topics
             for n from 0 for start = (point)
             for open = (memq n emacs-harness-ui--expanded)
             do (insert (propertize (format " %s %02d  " (if open "−" "+") (1+ n))
                                    'face 'shadow))
             (insert-text-button title 'action #'emacs-harness-ui--toggle-button
                                 'follow-link t 'help-echo "Show or hide details")
             (insert "\n")
             (when open
               (insert (propertize detail 'line-prefix "     " 'wrap-prefix "     ")
                       "\n"))
             (put-text-property start (point) 'emacs-harness-row n))
    (set-buffer-modified-p nil))
  (emacs-harness-ui--go row))

(defun emacs-harness-ui-next (&optional count)
  "Move COUNT sections forward."
  (interactive "p")
  (emacs-harness-ui--go (max 0 (min (1- (length emacs-harness-ui--topics))
                                    (+ (emacs-harness-ui--row) (or count 1))))))

(defun emacs-harness-ui-previous ()
  "Move one section backward."
  (interactive)
  (emacs-harness-ui-next -1))

(defun emacs-harness-ui--toggle-button (button)
  "Toggle the row containing BUTTON."
  (goto-char (button-start button))
  (emacs-harness-ui-toggle))

(defun emacs-harness-ui-toggle ()
  "Expand or collapse the current section."
  (interactive)
  (let ((row (emacs-harness-ui--row)))
    (if (memq row emacs-harness-ui--expanded)
        (setq emacs-harness-ui--expanded (delq row emacs-harness-ui--expanded))
      (push row emacs-harness-ui--expanded))
    (emacs-harness-ui--draw row)))

(defun emacs-harness-ui-info ()
  "Open the relevant Emacs Lisp manual section."
  (interactive)
  (info (concat "(elisp)" (nth 1 (nth (emacs-harness-ui--row)
                                      emacs-harness-ui--topics)))))

(defun emacs-harness-ui-stop ()
  "Stop simulation and revoke pending refreshes."
  (interactive)
  (when emacs-harness-ui--run
    (cancel-timer emacs-harness-ui--run)
    (setq emacs-harness-ui--run nil
          emacs-harness-ui--status (format "Stopped at %d" emacs-harness-ui--count))
    (emacs-harness-ui-cancel-refresh)
    (force-mode-line-update)))

(defun emacs-harness-ui--paint ()
  "Refresh only status for the simulated stream."
  (cl-incf emacs-harness-ui--paints)
  (setq emacs-harness-ui--status
        (format "%s · %d events · %d updates"
                (if emacs-harness-ui--run "Running" "Done")
                emacs-harness-ui--count emacs-harness-ui--paints))
  (force-mode-line-update))

(defun emacs-harness-ui-run ()
  "Simulate an asynchronous burst without starting an agent."
  (interactive)
  (emacs-harness-ui-stop)
  (setq emacs-harness-ui--count 0 emacs-harness-ui--paints 0
        emacs-harness-ui--status "Running")
  (let ((buf (current-buffer)) timer)
    (setq timer
          (run-at-time
           0.02 0.02
           (lambda ()
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (when (eq timer emacs-harness-ui--run)
                   (cl-incf emacs-harness-ui--count)
                   (if (< emacs-harness-ui--count 150)
                       (emacs-harness-ui-request-refresh #'emacs-harness-ui--paint 0.15)
                     (emacs-harness-ui-stop)
                     (emacs-harness-ui--paint))))))))
    (setq emacs-harness-ui--run timer))
  (force-mode-line-update))

(defun emacs-harness-ui-quit ()
  "Close the lab and cancel its timers."
  (interactive)
  (emacs-harness-ui-stop)
  (quit-window t))

(defvar emacs-harness-ui-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (pair '(("n" . emacs-harness-ui-next) ("p" . emacs-harness-ui-previous)
                    ("RET" . emacs-harness-ui-toggle) ("i" . emacs-harness-ui-info)
                    ("g" . emacs-harness-ui-run) ("x" . emacs-harness-ui-stop)
                    ("q" . emacs-harness-ui-quit) ("?" . describe-mode)))
      (define-key map (kbd (car pair)) (cdr pair)))
    map)
  "Offline lab keys.")

(define-derived-mode emacs-harness-ui-mode special-mode "UI Lab"
  "Explore live UI recipes.  No network access or changes to the source.
\\{emacs-harness-ui-mode-map}"
  (visual-line-mode 1)
  (setq-local header-line-format '(:eval (emacs-harness-ui--header))
              mode-line-format '(:eval (emacs-harness-ui--keys)))
  (add-hook 'kill-buffer-hook #'emacs-harness-ui-stop nil t)
  (add-hook 'change-major-mode-hook #'emacs-harness-ui-stop nil t))

;;;###autoload
(defun emacs-harness-ui-demo ()
  "Open the interactive UI cookbook lab.  Use n/p, RET, g, x, i and q."
  (interactive)
  (let ((buffer (get-buffer-create "*Harness UI lab*")))
    (with-current-buffer buffer
      (unless (derived-mode-p 'emacs-harness-ui-mode)
        (emacs-harness-ui-mode)
        (setq emacs-harness-ui--expanded '(0))
        (emacs-harness-ui--draw 0)))
    (let ((win (emacs-harness-ui-display buffer)))
      (unless (window-live-p win) (user-error "No window available for the UI lab"))
      (select-window win))))

(provide 'emacs-harness-ui)
;;; emacs-harness-ui.el ends here
