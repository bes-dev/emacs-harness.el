;;; emacs-harness-graph.el --- Keyboard exploration of directed graphs -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Render local adjacency lists in a bounded tree.  Show shared nodes
;; without recursively expanding the same subgraph twice.
;;; Code:

(require 'emacs-harness-table)

(defun emacs-harness-graph-rows (root label edges directions depth)
  "Render ROOT using LABEL and EDGES, with DIRECTIONS up to DEPTH.
EDGES takes an ID and a reverse flag.  DIRECTIONS names the forward
and reverse relations.  Each direction has its own row budget."
  (let ((rows (list (list (list nil root) (vector "Focus" (funcall label root))))))
    (dolist (reverse '(nil t))
      (let ((seen (make-hash-table :test #'equal)) (budget 100)
            (relation (nth (if reverse 1 0) directions)))
        (cl-labels
            ((walk (path prefix level)
               (let ((rest (funcall edges (car path) reverse)))
                 (while (and rest (> budget 0))
                   (let* ((id (pop rest)) (branch (cons id path))
                          (known (gethash id seen)))
                     (cl-decf budget)
                     (push (list (cons reverse branch)
                                 (vector relation
                                         (concat prefix (if rest "├─ " "└─ ")
                                                 (funcall label id)
                                                 (cond ((member id path) " ↻")
                                                       (known " ↩")))))
                           rows)
                     (when (and (< level depth) (> budget 0)
                                (< level (gethash id seen most-positive-fixnum)))
                       (puthash id level seen)
                       (walk branch (concat prefix (if rest "│  " "   ")) (1+ level)))))
                 (when (and rest (zerop budget))
                   (push (list nil (vector relation "… focus a branch or jump with j")) rows)
                   (setq budget -1)))))
          (puthash root 0 seen)
          (walk (list root) "" 1))))
    (nreverse rows)))

(defun emacs-harness-graph-open (name root label edges directions visit choices &optional edge-visit edge-preview)
  "Open an owned graph NAME at ROOT.
LABEL maps an ID to text.  EDGES and DIRECTIONS follow
`emacs-harness-graph-rows'.  VISIT opens one ID.  CHOICES returns
a completion alist of unique labels and IDs on demand.  EDGE-VISIT
and EDGE-PREVIEW receive the source and destination of the edge."
  (let ((depth 2) past future view)
    (cl-labels
        ((draw ()
           (emacs-harness-graph-rows root label edges directions depth))
         (on-edge (fn row)
           (unless (caddr row) (user-error "Select a branch"))
           (if (car row) (funcall fn (cadr row) (caddr row))
             (funcall fn (caddr row) (cadr row))))
         (reset ()
           (with-current-buffer view (goto-char (point-min))))
         (focus (id)
           (unless (equal id root)
             (push root past)
             (setq future nil root id))
           (reset)))
      (setq view
            (emacs-harness-table-open
             name [("Relation" 14 nil) ("Node" 0 nil)] #'draw
             (append
              (when edge-visit
                (list (list "o" "Open reference"
                            (lambda (row) (on-edge edge-visit row)))))
              (when edge-preview
                (list (list "SPC" "Preview reference"
                            (lambda (row) (on-edge edge-preview row)))))
              (list
               (list "RET" "Open" (lambda (row) (funcall visit (cadr row))))
               (list "TAB" "Focus" (lambda (row) (focus (cadr row))))
               (list "j" "Jump" (lambda (_)
                                  (let ((items (funcall choices)))
                                    (focus (cdr (assoc (completing-read "Node: " items nil t) items)))))
                     t)
               (list "l" "Back" (lambda (_)
                                  (unless past (user-error "No earlier focus"))
                                  (push root future) (setq root (pop past)) (reset)) t)
               (list "r" "Forward" (lambda (_)
                                     (unless future (user-error "No later focus"))
                                     (push root past) (setq root (pop future)) (reset)) t)
               (list "+" "More levels" (lambda (_) (setq depth (min 6 (1+ depth)))) t)
               (list "-" "Fewer levels" (lambda (_) (setq depth (max 1 (1- depth)))) t)))
             t))
      (with-current-buffer view (goto-char (point-min)))
      view)))

(provide 'emacs-harness-graph)
;;; emacs-harness-graph.el ends here
