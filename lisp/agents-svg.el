;;; agents-svg.el --- Export a buffer as an SVG screenshot -*- lexical-binding: t -*-

;;; Commentary:
;; The macOS build of Emacs has no `x-export-frames', so this walks a
;; buffer's text, resolves faces, overlays, invisible text, display strings
;; and `:align-to' spaces, and writes the result as an SVG: an optional header
;; bar, the text, and an optional mode-line bar.  Every run of text is pinned
;; to its columns with `textLength', so the image lines up whatever monospace
;; font the viewer falls back to.
;;
;;   (agents-svg-export-buffer BUFFER FILE &rest PLIST)
;;
;; PLIST keys: :beg :end (region, default the whole buffer), :cols (width in
;; characters, default 110), :header and :mode-line (propertized strings, or
;; nil for no bar).  `agents-svg-redactions' rewrites text on the way out.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(defvar agents-svg-font "Victor Mono, Menlo, 'DejaVu Sans Mono', monospace")
(defvar agents-svg-font-size 14)
(defvar agents-svg-redactions nil
  "Alist of (REGEXP . REPLACEMENT) applied to every exported run of text.")

(defconst agents-svg--cw 0.6 "Character advance, in em.")
(defconst agents-svg--lh 1.5 "Line height, in em.")

;;;; Faces

(defun agents-svg--hex (color default)
  (let ((v (and (stringp color)
                (not (string-prefix-p "unspecified" color))
                (color-values color))))
    (if v (apply #'format "#%02x%02x%02x" (mapcar (lambda (c) (/ c 257)) v))
      default)))

(defun agents-svg--attr (face attr)
  "ATTR of FACE (a symbol, a list of faces or a plist), or nil if unspecified."
  (cond
   ((null face) nil)
   ((and (consp face) (keywordp (car face)))
    (let ((v (plist-get face attr)))
      (if (and v (not (eq v 'unspecified)))
          v
        (agents-svg--attr (plist-get face :inherit) attr))))
   ((consp face) (cl-some (lambda (f) (agents-svg--attr f attr)) face))
   ((and (symbolp face) (facep face))
    (let ((v (face-attribute face attr nil t)))
      (and (not (eq v 'unspecified)) v)))))

(defun agents-svg--style (face default-fg)
  "Style list (FG BG BOLD ITALIC) for FACE."
  (list (agents-svg--hex (agents-svg--attr face :foreground) default-fg)
        (agents-svg--hex (agents-svg--attr face :background) nil)
        (and (memq (agents-svg--attr face :weight)
                   '(bold semibold semi-bold extra-bold ultra-bold heavy black))
             t)
        (and (memq (agents-svg--attr face :slant) '(italic oblique)) t)))

;;;; Collecting text

(defun agents-svg--align-column (disp)
  "Column named by a `(space :align-to N)' DISP, or nil."
  (when (and (consp disp) (eq (car disp) 'space))
    (let ((to (plist-get (cdr disp) :align-to)))
      (and (numberp to) (round to)))))

(defun agents-svg--segments (buf beg end)
  "Runs (TEXT FACE PREFIX ALIGN) of BUF between BEG and END.
Overlays, invisible text and display strings are resolved; ALIGN is a
column to pad to before TEXT (from `:align-to' display specs)."
  (with-current-buffer buf
    (let ((pos beg) segs)
      (while (< pos end)
        (let* ((next (min end (next-char-property-change pos end)))
               (disp (get-char-property pos 'display))
               (face (or (get-char-property pos 'face)
                         (get-char-property pos 'font-lock-face)))
               (prefix (let ((p (get-char-property pos 'line-prefix)))
                         (and (stringp p) (substring-no-properties p)))))
          (cond
           ((invisible-p pos))
           ((stringp disp)
            (push (list (substring-no-properties disp)
                        (or (get-text-property 0 'face disp) face) prefix nil)
                  segs))
           ((agents-svg--align-column disp)
            (push (list "" face prefix (agents-svg--align-column disp)) segs))
           (disp)
           (t (push (list (buffer-substring-no-properties pos next) face prefix nil)
                    segs)))
          (setq pos next)))
      (nreverse segs))))

(defun agents-svg--string-segments (string)
  "Runs for a propertized STRING (a header or mode line)."
  (let ((pos 0) (n (length string)) segs)
    (while (< pos n)
      (let ((next (or (next-single-property-change pos 'face string) n)))
        (push (list (substring-no-properties string pos next)
                    (get-text-property pos 'face string) nil nil)
              segs)
        (setq pos next)))
    (nreverse segs)))

;;;; Laying out

(defun agents-svg--redact (text)
  (dolist (r agents-svg-redactions text)
    (setq text (replace-regexp-in-string (car r) (cdr r) text t t))))

(defun agents-svg--cells (segs default-fg)
  "Split SEGS into logical lines of cells (CHAR . STYLE)."
  (let ((lines nil) (line nil) (col 0) (line-start t))
    (cl-flet ((start-line (prefix)
                ;; Put the line prefix in front of the first thing on a line.
                (when line-start
                  (setq line-start nil)
                  (when prefix
                    (dolist (c (string-to-list prefix))
                      (push (cons c (agents-svg--style nil default-fg)) line)
                      (cl-incf col (char-width c)))))))
      (dolist (seg segs)
        (cl-destructuring-bind (text face prefix align) seg
          (let ((style (agents-svg--style face default-fg)))
            (when align
              (start-line prefix)
              (when (> align col)
                (dotimes (_ (- align col))
                  (push (cons ?\s style) line))
                (setq col align)))
            (dolist (c (string-to-list (agents-svg--redact text)))
              (if (eq c ?\n)
                  (progn (push (nreverse line) lines)
                         (setq line nil col 0 line-start t))
                (start-line prefix)
                (let ((chars (if (eq c ?\t) (make-list 4 ?\s) (list c))))
                  (dolist (ch chars)
                    (push (cons ch style) line)
                    (cl-incf col (char-width ch))))))))))
    (when line (push (nreverse line) lines))
    (nreverse lines)))

(defun agents-svg--wrap (cells cols)
  "Break one logical line of CELLS into visual lines of at most COLS columns."
  (if (<= (cl-loop for c in cells sum (char-width (car c))) cols)
      (list cells)
    (let* ((indent (cl-loop for c in cells while (eq (car c) ?\s) collect c))
           (indent-w (length indent))
           out cur (w 0) (last-space nil))
      (dolist (c cells)
        (when (> (+ w (char-width (car c))) cols)
          (if (and last-space (> last-space indent-w))
              (let ((head (cl-subseq cur 0 last-space))
                    (tail (nthcdr (1+ last-space) cur)))
                (push head out)
                (setq cur (append indent tail)
                      w (cl-loop for x in cur sum (char-width (car x)))))
            (push cur out)
            (setq cur (copy-sequence indent) w indent-w))
          (setq last-space nil))
        (setq cur (append cur (list c)))
        (cl-incf w (char-width (car c)))
        (when (eq (car c) ?\s) (setq last-space (1- (length cur)))))
      (when cur (push cur out))
      (nreverse out))))

(defun agents-svg--runs (cells)
  "Merge CELLS into runs (TEXT STYLE START-COL WIDTH)."
  (let (runs (col 0) cur-text cur-style cur-start (cur-w 0))
    (cl-flet ((flush ()
                (when cur-text
                  (push (list (apply #'string (nreverse cur-text)) cur-style cur-start cur-w)
                        runs))
                (setq cur-text nil cur-w 0)))
      (dolist (c cells)
        (unless (equal (cdr c) cur-style)
          (flush)
          (setq cur-style (cdr c) cur-start col))
        (unless cur-text (setq cur-start col))
        (push (car c) cur-text)
        (cl-incf cur-w (char-width (car c)))
        (cl-incf col (char-width (car c))))
      (flush))
    (nreverse runs)))

;;;; Emitting

(defun agents-svg--esc (s)
  (replace-regexp-in-string
   "[&<>\"]" (lambda (m) (pcase m ("&" "&amp;") ("<" "&lt;") (">" "&gt;") (_ "&quot;")))
   s t t))

(defun agents-svg--emit-line (cells x0 top fs cw lh default-fg)
  "SVG for one visual line of CELLS with its top at TOP."
  (let (rects texts)
    (dolist (run (agents-svg--runs cells))
      (cl-destructuring-bind (text style start width) run
        (cl-destructuring-bind (fg bg bold italic) style
          (when bg
            (push (format "<rect x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%.2f\" fill=\"%s\"/>"
                          (+ x0 (* start cw)) top (* width cw) lh bg)
                  rects))
          (unless (string-blank-p text)
            (push (format "<text x=\"%.2f\" y=\"%.2f\" fill=\"%s\"%s%s textLength=\"%.2f\" lengthAdjust=\"spacing\" xml:space=\"preserve\">%s</text>"
                          (+ x0 (* start cw)) (+ top (* lh 0.7)) (or fg default-fg)
                          (if bold " font-weight=\"bold\"" "")
                          (if italic " font-style=\"italic\"" "")
                          (* width cw) (agents-svg--esc text))
                  texts)))))
    (ignore fs)
    (concat (mapconcat #'identity (nreverse rects) "\n")
            "\n"
            (mapconcat #'identity (nreverse texts) "\n"))))

(cl-defun agents-svg-export-buffer (buf file &key beg end (cols 110) header mode-line)
  "Write BUF (or the region BEG..END) to FILE as an SVG.
HEADER and MODE-LINE are propertized strings drawn as bars above and below."
  (let* ((fs agents-svg-font-size)
         (cw (* fs agents-svg--cw))
         (lh (* fs agents-svg--lh))
         (pad 14)
         (default-fg (agents-svg--hex (face-attribute 'default :foreground nil t) "#000000"))
         (default-bg (agents-svg--hex (face-attribute 'default :background nil t) "#ffffff"))
         (beg (or beg (with-current-buffer buf (point-min))))
         (end (or end (with-current-buffer buf (point-max))))
         (body-cols (- cols 2))
         (visual (cl-loop for line in (agents-svg--cells (agents-svg--segments buf beg end) default-fg)
                          append (agents-svg--wrap line body-cols)))
         (bar-h (* lh 1.5))
         (width (+ (* cols cw) (* 2 pad)))
         (x0 (+ pad cw))
         (y (+ pad (if header bar-h 0) (* lh 0.5)))
         (parts nil))
    (cl-flet ((bar (string face top)
                (let* ((bg (agents-svg--hex (face-attribute face :background nil t) "#eeeeee"))
                       (fg (agents-svg--hex (face-attribute face :foreground nil t) default-fg))
                       (cells (agents-svg--cells (agents-svg--string-segments string) fg)))
                  (push (format "<rect x=\"%.2f\" y=\"%.2f\" width=\"%.2f\" height=\"%.2f\" fill=\"%s\"/>"
                                0 top width bar-h bg)
                        parts)
                  (push (agents-svg--emit-line (car cells) x0 (+ top (* lh 0.25)) fs cw lh fg)
                        parts))))
      (dolist (cells visual)
        (push (agents-svg--emit-line cells x0 y fs cw lh default-fg) parts)
        (cl-incf y lh))
      (let* ((body-bottom (+ y (* lh 0.5)))
             (total (+ body-bottom (if mode-line bar-h pad))))
        (when header (bar header 'header-line 0))
        (when mode-line (bar mode-line 'mode-line body-bottom))
        (with-temp-file file
          (insert (format "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 %.0f %.0f\" width=\"%.0f\" height=\"%.0f\" font-family=\"%s\" font-size=\"%d\">\n"
                          width total width total (agents-svg--esc agents-svg-font) fs))
          (insert (format "<rect width=\"%.0f\" height=\"%.0f\" rx=\"8\" fill=\"%s\"/>\n"
                          width total default-bg))
          (insert (format "<clipPath id=\"w\"><rect width=\"%.0f\" height=\"%.0f\" rx=\"8\"/></clipPath>\n<g clip-path=\"url(#w)\">\n"
                          width total))
          ;; Bars were pushed first or last depending on order; draw backgrounds
          ;; (rects) before text by emitting parts in push order reversed.
          (insert (mapconcat #'identity (nreverse parts) "\n"))
          (insert "\n</g>\n</svg>\n"))
        file))))

(provide 'agents-svg)
;;; agents-svg.el ends here
