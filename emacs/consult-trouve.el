;;; consult-trouve.el --- Search Trouvé's index with consult  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Grant Rosson
;; SPDX-License-Identifier: GPL-3.0-only
;; Package-Requires: ((emacs "28.1") (consult "2.0"))
;; Version: 0.7

;;; Commentary:

;; Full-text search over the files Trouvé has indexed, from the minibuffer.
;; Results come live as you type, grouped by file: under each file's name
;; are up to `consult-trouve-lines' lines around the matches, with the page
;; number for PDFs.  Files that match only by name, tag or the like are
;; listed by name under their folder.  The search syntax is the same as in Trouvé's search
;; box ("short story", kafka NEAR prague, -draft, name:report, tag:x ...),
;; including:
;;
;;   type:pdf  type:org,md  -type:epub     file types (also word, text, html)
;;   after:2024  after:2024-03-15  after:30d   modified on/after (d w m y ago)
;;   before:2023-06  before:1y               modified before
;;
;; Databases: it searches Trouvé's main database, or the ones in
;; `consult-trouve-databases'.  With a prefix argument (C-u M-x
;; consult-trouve) it asks which to search, several allowed, or "All".
;; When the results come from several databases, each file's title says
;; which ones it is in.
;;
;; Narrowing: type "p SPC" for PDFs, "o SPC" Org, "e SPC" EPUB, "d SPC"
;; Word, at the start of the input (see `consult-trouve-narrow').
;;
;; Every match in one file: press `consult-trouve-all-key' (C-l)
;; on a result to list every passage in that file, with a preview as you
;; move: the page itself for PDFs, the file for text files.  C-M-v and
;; C-M-S-v scroll the preview, S- with an arrow key scrolls it a little,
;; and so does the trackpad.  C-= and C-- (or with Command, or a pinch) zoom
;; a PDF page, and C-0 fits it to the window's width.  C-l again goes back
;; to the search.
;;
;; Picking a line:
;;  - in a PDF: opens it in the Mac's default PDF app, or the one named in
;;    `consult-trouve-pdf-app'.  In PDF Expert and Preview it also goes to
;;    that page, by pressing Go to Page (Option-Command-G) for you, so Emacs
;;    needs Accessibility permission (System Settings > Privacy & Security).
;;    Other apps just open the file (see `consult-trouve-page-apps').
;;  - in a text file (`consult-trouve-emacs-extensions'): opens it in Emacs
;;    at that line.
;;  - anything else opens in its default app.
;;
;; Reading shelves: M-x consult-trouve-shelf asks for a shelf (those set
;; in Trouvé's Settings > Reading) and lists its files, in the order you
;; put them in Trouvé, with the last page Trouvé showed.  Picking a PDF
;; opens it, at that page in the apps above.
;;
;; Needs the `trouve-search' program, which comes inside Trouvé.app (build.sh
;; also puts a copy in ~/.local/bin).  See `consult-trouve-program'.
;;
;;   (use-package consult-trouve
;;     :load-path "~/path/to/this-file's-folder"
;;     :commands (consult-trouve consult-trouve-shelf))

;;; Code:

(require 'cl-lib)
(require 'consult)
(require 'subr-x)
(require 'seq)
(require 'ucs-normalize)

(declare-function org-fold-show-context "org-fold" (&optional key))

(defgroup consult-trouve nil
  "Search Trouvé's index with consult."
  :group 'consult
  :prefix "consult-trouve-")

(defcustom consult-trouve-program
  (or (executable-find "trouve-search")
      (seq-find #'file-executable-p
                (mapcar #'expand-file-name
                        '("~/.local/bin/trouve-search"
                          "/Applications/Trouvé.app/Contents/Helpers/trouve-search"
                          "~/Applications/Trouvé.app/Contents/Helpers/trouve-search")))
      "/Applications/Trouvé.app/Contents/Helpers/trouve-search")
  "Path of the trouve-search program.
By default the one on your PATH or in ~/.local/bin (where build.sh puts
it), else the one inside Trouvé.app in /Applications or ~/Applications.
Set this if you keep the app somewhere else."
  :type 'file)

(defcustom consult-trouve-limit 100
  "Most files to show."
  :type 'integer)

(defcustom consult-trouve-lines 5
  "Most matching lines to show under each file."
  :type 'integer)

(defcustom consult-trouve-folders nil
  "Only search inside these folders.  nil searches everything Trouvé indexes."
  :type '(repeat directory))

(defcustom consult-trouve-databases nil
  "Which of Trouvé's databases to search.
nil: the main one.  `all': every one.  Or a list of their names, as
Trouvé shows them (case doesn't matter)."
  :type '(choice (const :tag "The main database" nil)
                 (const :tag "All databases" all)
                 (repeat :tag "These databases" string)))

(defcustom consult-trouve-pdf-app nil
  "Mac app that opens PDF results, such as \"PDF Expert\".
nil: the Mac's default app for the file."
  :type '(choice (const :tag "The default PDF app" nil)
                 (string :tag "App name")))

(defcustom consult-trouve-page-apps
  '(("PDF Expert" label t)
    ("Preview" number nil))
  "PDF apps that can be turned to the matching page: (APP NUMBERING SEARCH).
APP is the app's name, as in /Applications.  It must open its Go to
Page box with Option-Command-G.  NUMBERING is what that box takes:
`label', the printed page number (\"xii\", \"36\"), or `number', the
page's position in the file.  (Preview takes the position, unless \"Use
logical page numbers\" is on in its settings; then use `label'.)  A
non-nil SEARCH also allows `consult-trouve-pdf-search' there; the app's
search box must be on Command-F and must not leave the page as you type.
Apps not listed just open the file."
  :type '(alist :key-type (string :tag "App name")
                :value-type (list (choice :tag "Go to Page takes"
                                          (const :tag "Printed page number" label)
                                          (const :tag "Position in the file" number))
                                  (boolean :tag "Fill in the search box"))))

(defcustom consult-trouve-emacs-extensions
  '("txt" "text" "md" "markdown" "org" "tex" "bib" "el" "rst" "adoc"
    "csv" "tsv" "json" "yaml" "yml" "xml" "html" "htm" "log")
  "File extensions that open in Emacs rather than in another app."
  :type '(repeat string))

(defcustom consult-trouve-narrow
  '((?p "PDF" "pdf")
    (?o "Org" "org")
    (?e "EPUB" "epub")
    (?d "Word" "doc" "docx"))
  "Narrowing keys: (KEY NAME EXTENSION...)."
  :type '(repeat (cons character (cons string (repeat string)))))

(defcustom consult-trouve-pdf-search t
  "When non-nil, also put the matched word in the PDF app's search box.
Only in apps that `consult-trouve-page-apps' allows it for."
  :type 'boolean)

(defcustom consult-trouve-all-key "C-l"
  "Key that lists every match in the current file, and goes back from that list."
  :type 'key)

(defface consult-trouve-name
  '((t :inherit consult-highlight-match :weight bold))
  "Face for file names in the group titles.")

(defface consult-trouve-match
  '((t :inherit consult-highlight-match))
  "Face for matches in the lines.")

(defface consult-trouve-page
  '((t :inherit consult-line-number))
  "Face for page numbers.")

(defface consult-trouve-folder
  '((t :inherit shadow))
  "Face for the folder in the group titles.")

(defface consult-trouve-database
  '((t :inherit consult-key))
  "Face for the database names in the group titles.")

(defvar consult-trouve--history nil)

(defvar consult-trouve--query nil
  "The search text the current results are for.")

(defvar consult-trouve--databases nil
  "The databases this search is over, as in `consult-trouve-databases'.")

;;;; Running trouve-search

(defun consult-trouve--builder (input)
  "Command line for INPUT, the search text.
INPUT goes to trouve-search whole: `consult--command-split' would take
Trouvé's -word exclusions for command-line options."
  (let ((query (string-trim (substring-no-properties input))))
    (unless (string-empty-p query)
      (setq consult-trouve--query query)
      (append (list consult-trouve-program
                    "--limit" (number-to-string consult-trouve-limit)
                    "--lines" (number-to-string consult-trouve-lines))
              (consult-trouve--database-args consult-trouve--databases)
              (mapcan (lambda (dir) (list "--in" (expand-file-name dir)))
                      consult-trouve-folders)
              (list "--" query)))))

(defun consult-trouve--database-args (databases)
  "trouve-search options for DATABASES (see `consult-trouve-databases')."
  (cond ((eq databases 'all) (list "--all"))
        ((consp databases) (mapcan (lambda (name) (list "--db" name)) databases))))

(defun consult-trouve--ask-databases ()
  "Ask which databases to search: several names, or \"All\"."
  (let* ((names (consult-trouve--lines "--list-dbs"))
         (chosen (completing-read-multiple
                  "Search databases (comma between them): " (cons "All" names) nil t)))
    (cond ((or (null chosen) (member "All" chosen)) 'all)
          (t chosen))))

(defun consult-trouve--lines (&rest args)
  "Output lines of trouve-search run with ARGS."
  (with-temp-buffer
    (when (eq 0 (apply #'call-process consult-trouve-program nil '(t nil) nil args))
      (split-string (buffer-string) "\n" t))))

;;;; Results

(defun consult-trouve--highlight (text)
  "Turn the \\1 ... \\2 marks in TEXT into faces."
  (let ((in-match nil)
        (out nil))
    (dolist (part (split-string text "[\1\2]"))
      (push (if in-match (propertize part 'face 'consult-trouve-match) part) out)
      (setq in-match (not in-match)))
    (apply #'concat (nreverse out))))

(defvar consult-trouve--ebook-titles (make-hash-table :test #'equal)
  "Titles of the BookOrbit ebooks seen in results, by their \"bookorbit:ID\" path.")

(defun consult-trouve--ebook-p (path)
  "Whether PATH names a BookOrbit ebook (it has no file)."
  (string-prefix-p "bookorbit:" path))

(defun consult-trouve--remember-ebook (path kind)
  "Note the title in KIND (\"BookOrbit ebook: Title\") of the ebook PATH."
  (when (and (consult-trouve--ebook-p path) (string-match "\\`[^:]*: \\(.*\\)\\'" kind))
    (puthash path (match-string 1 kind) consult-trouve--ebook-titles)))

(defun consult-trouve--name (path)
  "The name to show for PATH: a file's name, or an ebook's title."
  (if (consult-trouve--ebook-p path)
      (or (gethash path consult-trouve--ebook-titles) path)
    (file-name-nondirectory path)))

(defun consult-trouve--narrow-key (path)
  "Narrowing key for the type of PATH, or nil."
  (let ((ext (downcase (or (file-name-extension path) ""))))
    (car (seq-find (lambda (entry) (member ext (cddr entry))) consult-trouve-narrow))))

(defun consult-trouve--where (path)
  "PATH's abbreviated folder.
A BookOrbit ebook has no folder."
  (if (consult-trouve--ebook-p path)
      "BookOrbit"
    (abbreviate-file-name (file-name-directory path))))

(defun consult-trouve--fit-folder (folder room)
  "FOLDER (ending in a slash) cut to ROOM columns by dropping middle folders.
The first folder and as many of the last ones as fit are kept:
\"~/…/Novels/Austen/\"."
  (if (<= (string-width folder) room)
      folder
    (let* ((parts (split-string (directory-file-name folder) "/"))
           (first (pop parts))
           (short nil))
      (while (and parts (not short))
        (pop parts)
        (let ((try (concat (string-join (append (list first "…") parts) "/") "/")))
          (when (<= (string-width try) room) (setq short try))))
      (or short "…/"))))

(defun consult-trouve--title (path &optional databases)
  "Group title for the file at PATH: its folder and name.
Middle folders are left out when the line would be too wide for the frame.
DATABASES, when the search was over several, are the ones it is in."
  (let* ((ebook (consult-trouve--ebook-p path))
         (name (consult-trouve--name path))
         (after (consult-trouve--in-databases databases))
         ;; The 10 columns are for the lines Vertico draws around a title.
         (folder (if ebook ""
                   (consult-trouve--fit-folder
                    (abbreviate-file-name (file-name-directory path))
                    (- (frame-width) (string-width name) (string-width after) 10)))))
    (concat (propertize folder 'face 'consult-trouve-folder)
            (propertize name 'face 'consult-trouve-name)
            (when ebook (propertize "  BookOrbit" 'face 'consult-trouve-folder))
            after
            ;; Invisible, so two files whose shortened titles read the same stay apart.
            (propertize (concat " " path) 'invisible t))))

(defun consult-trouve--in-databases (databases)
  "The names of DATABASES in brackets, or \"\" when there are none."
  (if databases
      (propertize (concat "  [" (string-join databases ", ") "]") 'face 'consult-trouve-database)
    ""))

(defun consult-trouve--name-terms (query)
  "The words and phrases of QUERY that are looked for in file names.
Those are the plain ones and the ones after name: or title:."
  (let ((case-fold-search nil)
        (start 0)
        (terms nil))
    (while (string-match "\\(-\\)?\\(?:\\([[:alpha:]]+\\):\\)?\\(?:\"\\([^\"]*\\)\"?\\|\\([^][:space:]()\"]+\\)\\)"
                         query start)
      (setq start (match-end 0))
      (let ((minus (match-string 1 query))
            (field (match-string 2 query))
            (term (or (match-string 3 query) (match-string 4 query))))
        (when (and (not minus)
                   (or (not field) (member (downcase field) '("name" "title")))
                   (not (string-match-p "\\`\\(?:AND\\|OR\\|NOT\\|NEAR\\(?:/[0-9]+\\)?\\)\\'" term))
                   (string-match-p "[[:alnum:]]" term))
          (push term terms))))
    (nreverse terms)))

(defun consult-trouve--highlight-name (name query)
  "NAME with the words of QUERY highlighted, ignoring case and accents."
  ;; Decomposed, an accented letter is the letter and then its accents.
  (let ((name (ucs-normalize-NFD-string name))
        (case-fold-search t))
    (dolist (term (consult-trouve--name-terms query) name)
      (let ((regexp (concat "\\(?:\\`\\|[^[:alnum:]]\\)\\("
                            (mapconcat
                             (lambda (word)
                               (mapconcat (lambda (char) (concat (regexp-quote (string char)) "[\u0300-\u036f]*"))
                                          (replace-regexp-in-string
                                           "[\u0300-\u036f]" "" (ucs-normalize-NFD-string word))
                                          ""))
                             (split-string term "[^[:alnum:]\u0300-\u036f]+" t)
                             "[^[:alnum:]]+")
                            "\\)"))
            (start 0))
        (while (string-match regexp name start)
          (setq start (match-end 1))
          (add-face-text-property (match-beginning 1) start 'consult-trouve-match nil name))))))

(defun consult-trouve--folder-title (path)
  "Group title for files without lines to show: the folder PATH is in."
  (if (consult-trouve--ebook-p path)
      (propertize "BookOrbit" 'face 'consult-trouve-folder)
    (let ((folder (abbreviate-file-name (file-name-directory path))))
      (concat (propertize (consult-trouve--fit-folder folder (- (frame-width) 10))
                          'face 'consult-trouve-folder)
              ;; As in `consult-trouve--title'.
              (propertize (concat " " folder) 'invisible t)))))

(defun consult-trouve--file-line (path databases)
  "Line for the file at PATH itself, when no lines in it match.
DATABASES are as in `consult-trouve--title'."
  (concat "  "
          (consult-trouve--highlight-name (consult-trouve--name path) (or consult-trouve--query ""))
          (consult-trouve--in-databases databases)))

(defun consult-trouve--format (lines)
  "Turn trouve-search output LINES into candidates, one per matching line."
  (let (result)
    (dolist (line lines (nreverse result))
      (pcase (split-string line "\t")
        ;; A fifth field, when several databases were searched: the ones the file is in.
        (`(,path ,kind ,_pages ,excerpts . ,more)
         (consult-trouve--remember-ebook path kind)
         (let* ((parts (split-string excerpts "\x1e" t))
                (databases (and (car more) (split-string (car more) "\x1f" t)))
                (props (list 'consult-trouve--path path
                             'consult-trouve--group
                             (if parts
                                 (consult-trouve--title path databases)
                               (consult-trouve--folder-title path))
                             'consult-trouve--type (consult-trouve--narrow-key path)))
                ;; Invisible, so lines that read the same in two files stay apart.
                (tag (propertize (concat " " path) 'invisible t)))
           (if (null parts)
               (push (apply #'propertize
                            (concat (consult-trouve--file-line path databases) tag)
                            props)
                     result)
             (dolist (part parts)
               ;; More fields, from --file: where the match is (see `consult-trouve--find-near').
               (pcase-let* ((`(,page ,label ,text . ,rest) (split-string part "\x1f"))
                            (page (string-to-number page)))
                 (push (apply #'propertize
                              (concat (if (> page 0)
                                          (propertize (format "%6s  " (concat "p." label))
                                                      'face 'consult-trouve-page)
                                        "  ")
                                      (consult-trouve--highlight text)
                                      tag)
                              'consult-trouve--page page
                              'consult-trouve--label label
                              'consult-trouve--excerpt text
                              'consult-trouve--place rest
                              props)
                       result))))))))))

(defun consult-trouve--group (cand transform)
  "Group CAND under its file; with TRANSFORM, the line itself."
  (if transform cand (get-text-property 0 'consult-trouve--group cand)))

(defun consult-trouve--narrow-p (cand)
  "Whether CAND is of the type narrowed to."
  (eq (get-text-property 0 'consult-trouve--type cand) consult--narrow))

;;;; Opening a result

(defconst consult-trouve--goto-page-script "
property theApp : \"\"

on isFront()
  try
    tell application \"System Events\" to return frontmost of application process theApp
  end try
  return false
end isFront

-- Keystrokes go to whatever app is in front: stop if that isn't the PDF app (any more).
on checkFront()
  tell application \"System Events\" to set inFront to frontmost of application process theApp
  if not inFront then error theApp & \" isn't in front\"
end checkFront

on run argv
  set thePage to item 1 of argv
  set theName to item 2 of argv
  set theApp to item 3 of argv
  set theTerm to item 4 of argv
  tell application theApp to activate
  -- Wait (up to 10 s) until the app is in front,
  repeat 50 times
    if isFront() then exit repeat
    delay 0.2
  end repeat
  checkFront()
  tell application \"System Events\"
    -- then (up to 3 s) for the file's window, if its title has the file name.
    repeat 15 times
      try
        if name of front window of application process theApp contains theName then exit repeat
      end try
      delay 0.2
    end repeat
    delay 0.5
    -- Go to the page first, then put the word in the search box without pressing
    -- Return, so the search lists the hits but doesn't jump away from the page.
    if (item 5 of argv) is not \"1\" then
      my checkFront()
      keystroke \"g\" using {option down, command down}
      delay 0.5
      my checkFront()
      keystroke thePage
      keystroke return
      delay 0.6
    end if
    if theTerm is not \"\" then
      my checkFront()
      keystroke \"f\" using {command down}
      delay 0.4
      my checkFront()
      keystroke \"a\" using {command down}
      keystroke theTerm
    end if
  end tell
end run"
  "AppleScript that searches for a word and presses Go to Page in the PDF app.")

(defconst consult-trouve--default-app-script "
use framework \"AppKit\"
use scripting additions
on run argv
  set theFile to current application's |NSURL|'s fileURLWithPath:(item 1 of argv)
  set theApp to current application's NSWorkspace's sharedWorkspace()'s URLForApplicationToOpenURL:theFile
  if theApp is missing value then return \"\"
  return theApp's |path|() as text
end run"
  "AppleScript that prints the path of the app that opens a file by default.")

(defun consult-trouve--pdf-app-name (path)
  "Name of the app that will open the PDF at PATH, or nil if unknown."
  (or consult-trouve-pdf-app
      (with-temp-buffer
        (when (eq 0 (call-process "osascript" nil '(t nil) nil
                                  "-e" consult-trouve--default-app-script path))
          (let ((app (string-trim (buffer-string))))
            (unless (string-empty-p app)
              (file-name-base (directory-file-name app))))))))

(defun consult-trouve--goto-page (app path page label &optional term)
  "Turn APP's window for PATH to PAGE, then put TERM in its search box.
PAGE is the physical page number; LABEL is what to type in APP's Go to
Page box (see `consult-trouve-page-apps').
If macOS refuses (no Accessibility permission, say), the error is shown
in the echo area and kept in the buffer *consult-trouve*."
  (unless (and (eql page 1) (not term))
    (let ((name (file-name-nondirectory path))
          (log (get-buffer-create " *consult-trouve-osascript*")))
      (with-current-buffer log (erase-buffer))
      (message "Opening %s at page %s" name label)
      (make-process
       :name "consult-trouve-page"
       :buffer log
       :command (list "osascript" "-e" consult-trouve--goto-page-script
                      label (file-name-base path) app (or term "")
                      (number-to-string page))
       :connection-type 'pipe
       :noquery t
       :sentinel
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (let ((output (with-current-buffer log (string-trim (buffer-string)))))
             (unless (eq (process-exit-status proc) 0)
               (with-current-buffer (get-buffer-create "*consult-trouve*")
                 (goto-char (point-max))
                 (insert (format-time-string "%F %T ") name " p." label ": " output "\n"))
               (message "Couldn't turn %s to page %s: %s" name label output)))))))))

(defun consult-trouve--search-term (excerpt query)
  "The word to search for in the PDF app: EXCERPT's match, else QUERY's first term."
  (when consult-trouve-pdf-search
    (if (and excerpt (string-match "\1\\([^\2]+\\)\2" excerpt))
        (match-string 1 excerpt)
      (and query (car (consult-trouve--lines "--terms" "--" query))))))

(defun consult-trouve--open-pdf (path page label query &optional excerpt)
  "Open PATH in the PDF app at PAGE (printed LABEL), searching for EXCERPT's match.
The page and search only happen in apps in `consult-trouve-page-apps'.
When PAGE is 0 (a PDF Trouvé hasn't read again since it began storing
pages), look for the first page that matches QUERY.  That can take a
while in a big PDF, so it runs in the background and the page turns once
it is known."
  (let* ((app (consult-trouve--pdf-app-name path))
         (settings (cdr (assoc app consult-trouve-page-apps)))
         (numbering (nth 0 settings))
         (search (nth 1 settings)))
    (apply #'call-process "open" nil 0 nil
           (if consult-trouve-pdf-app (list "-a" consult-trouve-pdf-app path) (list path)))
    (cl-flet ((turn (page label)
                (consult-trouve--goto-page
                 app path page
                 (if (eq numbering 'number) (number-to-string page) label)
                 (and search (consult-trouve--search-term excerpt query)))))
      (cond
       ((not settings)
        ;; The app can't be turned from here, so just say where the match is.
        (when (and page (> page 1))
          (message "%s: the match is on page %s" (file-name-nondirectory path) label)))
       ((and page (> page 0)) (turn page label))
       (query
        (let ((name (file-name-nondirectory path))
              (output "")
              (err (make-pipe-process :name "consult-trouve-find-page-err"
                                      :noquery t :filter #'ignore)))
          (message "Finding the page in %s…" name)
          (make-process
           :name "consult-trouve-find-page"
           :command (list consult-trouve-program "--page" path "--" query)
           :connection-type 'pipe
           :noquery t
           :stderr err
           :filter (lambda (_proc chunk) (setq output (concat output chunk)))
           :sentinel
           (lambda (proc _event)
             (when (memq (process-status proc) '(exit signal))
               (delete-process err)
               ;; The output is "page TAB label".
               (pcase-let ((`(,page ,label) (split-string (string-trim output) "\t")))
                 (if (and (eq (process-exit-status proc) 0)
                          page label (string-match-p "\\`[0-9]+\\'" page))
                     (turn (string-to-number page) label)
                   (message nil))))))))))))

(defun consult-trouve--words-regexp (text)
  "Regexp for the words of TEXT, allowing any punctuation, space or line break
between them (a phrase in the search comes without its punctuation)."
  (mapconcat #'regexp-quote (split-string text "[^[:alnum:]]+" t) "[^[:alnum:]]+"))

(defun consult-trouve--open-in-emacs (path excerpt query)
  "Visit PATH and go to EXCERPT's match, or else the first match of QUERY."
  (find-file path)
  (let ((case-fold-search t)
        (tries nil)
        found)
    ;; The match with the words after it, then fewer of them, then the search terms.
    (when (and excerpt (string-match "\1\\([^\2]*\\)\2\\([^\1…]*\\)" excerpt))
      (let ((hit (match-string 1 excerpt))
            (after (split-string (match-string 2 excerpt))))
        (dolist (n '(6 3 0))
          (push (string-join (cons hit (seq-take after n)) " ") tries))
        (setq tries (nreverse tries))))
    (when query
      (setq tries (append tries (consult-trouve--lines "--terms" "--" query))))
    (save-restriction
      (widen)
      (save-excursion
        (while (and tries (not found))
          (goto-char (point-min))
          (when (re-search-forward (consult-trouve--words-regexp (pop tries)) nil t)
            (setq found (match-beginning 0))))))
    (when found
      (goto-char found)
      (recenter))))

(defun consult-trouve--open-ebook (path)
  "Open the BookOrbit ebook PATH (\"bookorbit:ID\") on its BookOrbit page."
  (let ((url (car (consult-trouve--lines "--ebook-url" path))))
    (if url (browse-url url) (user-error "Trouvé doesn't know the BookOrbit server (open Trouvé once)"))))

(defun consult-trouve--open (cand)
  "Open the file of CAND at its line."
  (let* ((path (get-text-property 0 'consult-trouve--path cand))
         (page (get-text-property 0 'consult-trouve--page cand))
         (label (get-text-property 0 'consult-trouve--label cand))
         (excerpt (get-text-property 0 'consult-trouve--excerpt cand))
         (ext (downcase (or (file-name-extension path) ""))))
    (cond
     ((consult-trouve--ebook-p path) (consult-trouve--open-ebook path))
     ((equal ext "pdf") (consult-trouve--open-pdf path page label consult-trouve--query excerpt))
     ((member ext consult-trouve-emacs-extensions)
      (consult-trouve--open-in-emacs path excerpt consult-trouve--query))
     (t (call-process "open" nil 0 nil path)))))

;;;; Every match in one file

(defun consult-trouve--key (action)
  "Keymap in which `consult-trouve-all-key' throws what ACTION returns."
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd consult-trouve-all-key)
                (lambda ()
                  (interactive)
                  (when-let* ((value (funcall action)))
                    (throw 'consult-trouve--key value))))
    map))

(defun consult-trouve--current ()
  "The candidate selected in the minibuffer."
  (run-hook-with-args-until-success 'consult--completion-candidate-hook))

(defun consult-trouve--every (path query)
  "Candidates for every passage of the file at PATH that matches QUERY."
  (consult-trouve--format
   (apply #'consult-trouve--lines
          (append (list "--file" path)
                  (consult-trouve--database-args consult-trouve--databases)
                  (list "--" query)))))

(defconst consult-trouve--page-buffer " *consult-trouve-preview*"
  "Name of the buffer that shows a PDF page.")

(defvar consult-trouve--zoom 1.0
  "How wide PDF pages are shown, 1 being the window's width.
It stays as you left it for the next page and the next search.")

(defvar-local consult-trouve--page-source nil
  "Function that gives the image file of the page shown here, for a size in pixels.")

(defvar-local consult-trouve--page-center '(0.5 . 0)
  "The place on the page to show in the middle, if it can be.
(ACROSS . DOWN), each from 0 to 1.")

(defvar-local consult-trouve--page-view nil
  "What is shown of the page, in pixels.
(LEFT TOP WIDTH HEIGHT PAGE-WIDTH PAGE-HEIGHT).")

(defvar consult-trouve--page-map
  (let ((map (make-sparse-keymap)))
    ;; mouse-4 and mouse-5 are the wheel on some systems.
    (dolist (event '([wheel-up] [wheel-down] [wheel-left] [wheel-right] [mouse-4] [mouse-5]))
      (define-key map event #'consult-trouve--wheel))
    (define-key map [pinch] #'consult-trouve--pinch)
    map)
  "Keymap on the page's image, for the wheel or trackpad.")

(defun consult-trouve--draw-page ()
  "Show the current buffer's page, zoomed.
It goes around `consult-trouve--page-center'."
  (when-let* ((window (get-buffer-window))
              ;; Zoomed in, the page is drawn again with more detail.
              (file (funcall consult-trouve--page-source (if (> consult-trouve--zoom 1) 3600 1800))))
    (let* ((room-width (window-body-width window t))
           (room-height (window-body-height window t))
           (image (create-image file 'png nil :width (round (* room-width consult-trouve--zoom))))
           (size (image-size image t))
           (width (min room-width (car size)))
           (height (min room-height (cdr size)))
           (left (consult-trouve--start (car consult-trouve--page-center) width (car size)))
           (top (consult-trouve--start (cdr consult-trouve--page-center) height (cdr size))))
      (setq consult-trouve--page-view (list left top width height (car size) (cdr size)))
      (erase-buffer)
      (when (< width room-width)        ; zoomed out: in the middle of the window
        (insert (propertize " " 'display `(space :width (,(/ (- room-width width) 2))))))
      (insert-image image nil nil (list left top width height))
      (put-text-property (point-min) (point-max) 'keymap consult-trouve--page-map)
      (goto-char (point-min)))))

(defun consult-trouve--start (middle shown whole)
  "Where to start showing SHOWN of WHOLE pixels.
MIDDLE (0 to 1) is in the middle, if it can be."
  (max 0 (min (- whole shown) (round (- (* middle whole) (/ shown 2.0))))))

(defun consult-trouve--move-page (right down)
  "Move the view of the page in the current buffer RIGHT and DOWN by pixels."
  (pcase-let ((`(,left ,top ,width ,height ,page-width ,page-height) consult-trouve--page-view))
    (when (and left (> page-width 0) (> page-height 0))
      (let ((left (max 0 (min (- page-width width) (+ left right))))
            (top (max 0 (min (- page-height height) (+ top down)))))
        (setq consult-trouve--page-center (cons (/ (+ left (/ width 2.0)) page-width)
                                                (/ (+ top (/ height 2.0)) page-height)))
        (consult-trouve--draw-page)))))

(defun consult-trouve--match-place (positions offset)
  "The place on the page, (ACROSS . DOWN), of the match nearest to OFFSET.
POSITIONS has the page's matches, each (OFFSET ACROSS . DOWN)."
  (let ((best nil))
    (dolist (position positions (or (cdr best) '(0.5 . 0)))
      (when (or (not best) (< (abs (- (car position) offset)) (abs (- (car best) offset))))
        (setq best position)))))

(defun consult-trouve--render (path page query dir size)
  "Draw PAGE of the PDF at PATH, SIZE pixels high, unless it is in DIR already.
QUERY's matches are highlighted.  Returns the file, or nil.  Where the
matches are goes to a file with \".at\" added to its name."
  (let ((png (expand-file-name (format "%d-%d.png" page size) dir)))
    (unless (file-exists-p png)
      (with-temp-file (concat png ".at")
        (call-process consult-trouve-program nil '(t nil) nil
                      "--render" (number-to-string page) path png
                      "--size" (number-to-string size) "--" query)))
    (and (file-exists-p png) png)))

(defun consult-trouve--show-page (path page offset query dir)
  "Show PAGE of the PDF at PATH, with the match at OFFSET in its text in view.
QUERY's matches are highlighted.  The images are kept in DIR."
  (when-let* ((source (lambda (size) (consult-trouve--render path page query dir size)))
              (png (funcall source (if (> consult-trouve--zoom 1) 3600 1800)))
              (positions (with-temp-buffer
                           (insert-file-contents (concat png ".at"))
                           (cons '(-1.0e+INF 0.5 . 0)   ; for a page without matches
                                 (mapcar (lambda (line)
                                           (pcase-let ((`(,offset ,down ,across)
                                                        (mapcar #'string-to-number (split-string line "\t"))))
                                             (cons offset (cons (or across 0.5) down))))
                                         (split-string (buffer-string) "\n" t))))))
    (switch-to-buffer (get-buffer-create consult-trouve--page-buffer) 'norecord)
    (setq cursor-type nil
          consult-trouve--page-source source
          consult-trouve--page-center (consult-trouve--match-place positions offset))
    (consult-trouve--draw-page)))

(defun consult-trouve--scroll (across down)
  "Scroll the preview by ACROSS and DOWN windowfuls (left and up when negative)."
  (when-let* ((window (minibuffer-selected-window)))
    (with-current-buffer (window-buffer window)
      (if consult-trouve--page-source
          (consult-trouve--move-page (round (* across (window-body-width window t)))
                                     (round (* down (window-body-height window t))))
        (with-selected-window window
          (ignore-errors (scroll-up (round (* down (window-body-height))))))))))

(defun consult-trouve--wheel (event)
  "Scroll the page by the wheel or trackpad EVENT."
  (interactive "e")
  (when-let* ((buffer (get-buffer consult-trouve--page-buffer)))
    (with-current-buffer buffer
      (let ((pixels (nth 4 event))      ; from a trackpad: (LEFT . UP)
            (step (* 3 (frame-char-height))))
        (if (and (consp pixels) (numberp (car pixels)) (numberp (cdr pixels))
                 (not (and (= 0 (car pixels)) (= 0 (cdr pixels)))))
            (consult-trouve--move-page (- (round (car pixels))) (- (round (cdr pixels))))
          (pcase (event-basic-type event)
            ((or 'wheel-up 'mouse-4) (consult-trouve--move-page 0 (- step)))
            ((or 'wheel-down 'mouse-5) (consult-trouve--move-page 0 step))
            ('wheel-left (consult-trouve--move-page (- step) 0))
            ('wheel-right (consult-trouve--move-page step 0))))))))

(defun consult-trouve--set-zoom (zoom)
  "Show PDF pages ZOOM times as wide as the window."
  (setq consult-trouve--zoom (max 0.25 (min 4.0 zoom)))
  (when (< (abs (- consult-trouve--zoom 1)) 0.01) (setq consult-trouve--zoom 1.0))
  (when-let* ((buffer (get-buffer consult-trouve--page-buffer))
              ((get-buffer-window buffer)))
    (with-current-buffer buffer (consult-trouve--draw-page))))

(defvar consult-trouve--pinch-start 1.0
  "The zoom when the trackpad pinch began.")

(defun consult-trouve--pinch (event)
  "Zoom the page by the trackpad pinch EVENT."
  (interactive "e")
  ;; (pinch POSITION DX DY SCALE ANGLE): SCALE is since the pinch began, which is
  ;; an event with nothing moved yet.
  (pcase-let ((`(,_ ,_ ,dx ,dy ,scale . ,_) event))
    (when (and (= dx 0) (= dy 0) (= scale 1))
      (setq consult-trouve--pinch-start consult-trouve--zoom))
    (consult-trouve--set-zoom (* consult-trouve--pinch-start scale))))

(defun consult-trouve--add-preview-keys (map)
  "Add the keys that scroll and zoom the preview to MAP, and return it."
  (pcase-dolist (`(,key ,across ,down)
                 '(("C-M-v" 0 0.8) ("C-M-S-v" 0 -0.8)
                   ("S-<down>" 0 0.2) ("S-<up>" 0 -0.2)
                   ("S-<right>" 0.2 0) ("S-<left>" -0.2 0)))
    (define-key map (kbd key)
                (lambda () (interactive) (consult-trouve--scroll across down))))
  ;; With Control, or with Command as in Mac apps.
  (dolist (modifier '("C-" "s-"))
    (pcase-dolist (`(,key . ,factor) '(("+" . 1.2) ("=" . 1.2) ("-" . 0.8333333) ("0" . nil)))
      (define-key map (kbd (concat modifier key))
                  (lambda ()
                    (interactive)
                    (consult-trouve--set-zoom (if factor (* consult-trouve--zoom factor) 1.0))))))
  map)

(defun consult-trouve--find-near (offset match after)
  "Bounds of the MATCH nearest to OFFSET in this buffer, as (START . END).
AFTER is the text that follows it: a place where more of that follows too
is preferred, because OFFSET can be off and MATCH can be common."
  (let ((case-fold-search t)
        (target (1+ offset))
        (words (split-string after "[^[:alnum:]]+" t))
        (found nil))
    ;; The last word may be cut off, but a regexp also matches the start of a word.
    (dolist (n '(6 3 1 0))
      (unless found
        (let ((regexp (concat "\\(" (consult-trouve--words-regexp match) "\\)"
                              (mapconcat (lambda (word) (concat "[^[:alnum:]]*" (regexp-quote word)))
                                         (seq-take words n) "")))
              (best nil))
          (save-excursion
            (goto-char (point-min))
            (while (and (re-search-forward regexp nil t)
                        (let* ((start (match-beginning 1))
                               (distance (abs (- start target))))
                          ;; Once the matches get farther away, the nearest has been seen.
                          (when (or (not best) (< distance best))
                            (setq best distance
                                  found (cons start (match-end 1))))))
              (goto-char (max (1+ (car found)) (cdr found))))))))
    found))

(defun consult-trouve--show-text (cand open overlay)
  "Show CAND's text file at its match, visiting it with OPEN and marking OVERLAY."
  (when-let* ((buf (funcall open (get-text-property 0 'consult-trouve--path cand))))
    (switch-to-buffer buf 'norecord)
    (widen)
    (pcase-let ((`(,offset ,match ,after) (get-text-property 0 'consult-trouve--place cand)))
      (when-let* ((match)
                  (bounds (consult-trouve--find-near (string-to-number offset) match (or after ""))))
        (goto-char (car bounds))
        (move-overlay overlay (car bounds) (cdr bounds) buf)
        (when (invisible-p (point)) (org-fold-show-context))
        (recenter)))))

(defun consult-trouve--preview (query)
  "State function that previews the matches of QUERY."
  (let ((open (consult--temporary-files))
        (overlay (make-overlay 1 1))
        (dir (make-temp-file "consult-trouve-" t))
        (windows nil))
    (overlay-put overlay 'face 'consult-preview-match)
    (delete-overlay overlay)
    (lambda (action cand)
      (cond
       ((and (eq action 'preview) cand)
        (unless windows (setq windows (current-window-configuration)))
        (let* ((path (get-text-property 0 'consult-trouve--path cand))
               (page (get-text-property 0 'consult-trouve--page cand))
               (ext (downcase (or (file-name-extension path) ""))))
          (delete-overlay overlay)
          (cond
           ((and (equal ext "pdf") (> (or page 0) 0) (display-images-p))
            (consult-trouve--show-page
             path page
             (string-to-number (or (car (get-text-property 0 'consult-trouve--place cand)) "0"))
             query dir))
           ((member ext consult-trouve-emacs-extensions)
            (consult-trouve--show-text cand open overlay)))))
       ((eq action 'exit)
        (delete-overlay overlay)
        (when windows (set-window-configuration windows))
        (funcall open)
        (delete-directory dir t))))))

(defun consult-trouve--pick-match (path query)
  "Pick one of all the passages of PATH that match QUERY, previewing each.
Returns the candidate, or `back' to return to the search."
  (let ((candidates (consult-trouve--every path query)))
    (if (not candidates)
        (progn (message "No matches in the text of %s" (consult-trouve--name path))
               (sit-for 1)
               'back)
      (catch 'consult-trouve--key
        (consult--read candidates
                       :prompt (format "%s (%d): " (consult-trouve--name path) (length candidates))
                       :lookup #'consult--lookup-member
                       :state (consult-trouve--preview query)
                       :preview-key '(:debounce 0.15 any)
                       :keymap (consult-trouve--add-preview-keys
                                (consult-trouve--key (lambda () 'back)))
                       :require-match t
                       :category 'consult-trouve
                       :sort nil)))))

;;;; Command

(defun consult-trouve--search (initial)
  "Read a result of the live search, starting with INITIAL.
Returns the candidate, or the path of the file to list every match of."
  (catch 'consult-trouve--key
    (consult--read
     (consult--process-collection #'consult-trouve--builder
       :transform (consult--async-transform #'consult-trouve--format))
     :prompt "Trouvé: "
     :lookup #'consult--lookup-member
     :group #'consult-trouve--group
     :narrow (list :predicate #'consult-trouve--narrow-p
                   :keys (mapcar (lambda (entry) (cons (car entry) (cadr entry)))
                                 consult-trouve-narrow))
     :keymap (consult-trouve--key
              (lambda ()
                (when-let* ((cand (consult-trouve--current))
                            (path (get-text-property 0 'consult-trouve--path cand))
                            ((not (consult-trouve--ebook-p path))))
                  path)))
     :initial initial
     :require-match t
     :category 'consult-trouve
     :history '(:input consult-trouve--history)
     :sort nil)))

;;;###autoload
(defun consult-trouve (&optional initial databases)
  "Search the files Trouvé has indexed, starting with INITIAL.
DATABASES says which of Trouvé's databases (see
`consult-trouve-databases', which is used when it is nil).  With a
prefix argument, ask which."
  (interactive
   (list nil (and current-prefix-arg
                  (progn
                    (unless (file-executable-p consult-trouve-program)
                      (user-error "Can't find trouve-search (see `consult-trouve-program')"))
                    (consult-trouve--ask-databases)))))
  (unless (file-executable-p consult-trouve-program)
    (user-error "Can't find trouve-search (see `consult-trouve-program')"))
  (setq consult-trouve--query nil
        consult-trouve--databases (or databases consult-trouve-databases))
  (let (cand done)
    (while (not done)
      (setq cand (consult-trouve--search initial))
      (if (not (and cand (not (get-text-property 0 'consult-trouve--path cand))))
          (setq done t)
        ;; A path: list its matches, then come back here if asked.
        (let ((query consult-trouve--query)
              (picked (consult-trouve--pick-match cand consult-trouve--query)))
          (if (eq picked 'back)
              (setq initial query)
            (setq cand picked done t)))))
    (when cand (consult-trouve--open cand))))

;;;; Reading shelves

(defun consult-trouve--shelves ()
  "The titles of Trouvé's reading shelves, as set in its Settings."
  (mapcar (lambda (line) (car (split-string line "\t")))
          (consult-trouve--lines "--list-shelves")))

(defun consult-trouve--ago (seconds)
  "How long ago SECONDS (since 1970) was, in days."
  (let ((days (floor (- (float-time) seconds) 86400)))
    (cond ((< days 1) "today")
          ((= days 1) "yesterday")
          (t (format "%d days ago" days)))))

(defun consult-trouve--shelf-candidates (shelf)
  "The files on SHELF as candidates.
They come from the main database, or the first of `consult-trouve-databases'."
  (let ((db (and (consp consult-trouve-databases) (list "--db" (car consult-trouve-databases)))))
    (mapcar
     (lambda (line)
       ;; path TAB kind TAB pages TAB last page TAB its label TAB when
       (pcase-let ((`(,path ,kind ,_pages ,page ,label ,when) (split-string line "\t")))
         (consult-trouve--remember-ebook path kind)
         (let ((page (and page (not (string-empty-p page)) (string-to-number page))))
           (propertize
            (concat (propertize (consult-trouve--name path) 'face 'consult-trouve-name)
                    (when page
                      (propertize (format "  p. %s · %s" label (consult-trouve--ago (string-to-number when)))
                                  'face 'consult-trouve-page))
                    (propertize (concat "  " (consult-trouve--where path))
                                'face 'consult-trouve-folder))
            'consult-trouve--path path
            'consult-trouve--page page
            'consult-trouve--label label))))
     (apply #'consult-trouve--lines "--shelf" shelf db))))

;;;###autoload
(defun consult-trouve-shelf (shelf)
  "Pick a file on one of Trouvé's reading shelves, SHELF, and open it.
A PDF opens at the last page Trouvé showed, in the apps in
`consult-trouve-page-apps'."
  (interactive
   (progn
     (unless (file-executable-p consult-trouve-program)
       (user-error "Can't find trouve-search (see `consult-trouve-program')"))
     (list (completing-read "Shelf: " (consult-trouve--shelves) nil t))))
  (let ((candidates (consult-trouve--shelf-candidates shelf)))
    (unless candidates (user-error "Nothing on %s" shelf))
    (let ((cand (consult--read candidates
                               :prompt (format "%s: " shelf)
                               :lookup #'consult--lookup-member
                               :require-match t
                               :category 'consult-trouve
                               :sort nil)))
      (when cand
        (setq consult-trouve--query nil)
        (consult-trouve--open cand)))))

(provide 'consult-trouve)
;;; consult-trouve.el ends here
