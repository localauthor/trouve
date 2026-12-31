<p align="center">
  <img src="Icon/AppIcon.svg" width="160" alt="Trouvé's icon: an owl standing on a book, with a magnifying glass on its wing">
</p>

# Trouvé

Trouvé is a Mac app for browsing, searching and reading your own documents. Add your folders of
PDFs, ebooks, notes and Word files and browse them in one list. Keep separate collections, such as
work and personal, in separate databases. Search their full text as you type, with each match shown
in context. Then read a PDF right there in the same window, opened at the first match, and keep
track of what you're reading now and next.

The window has three panes: **watched folders** on the left, a **file list**, and a **preview** below the list (or to its right).

<p align="center">
  <img src="docs/window.png" alt="Trouvé's window: folders, shelves and tags on the left, search results with excerpts at the top right, and the selected PDF with the matches highlighted below them">
  <br><sub>An illustration of the window, with sample files.</sub>
</p>

Your files stay where they are. Trouvé changes them only when you ask it to: renaming, moving to
the Trash, dropping files onto the list, tagging, commenting, or highlighting a PDF. The index
stays on your Mac.

It has full-text search with Boolean and proximity operators, Finder tags and comments, smart
folders and saved searches, reading shelves, PDF highlights and notes, searchable EPUBs, several
databases, an Emacs interface and optional [BookOrbit](https://github.com/bookorbit/bookorbit) support.

### The name

*Trouvé*: French for "found", from *trouver*, the verb behind the medieval *trouvères*.

Inside the project and on disk the name is spelled `Trouve`, without the accent, because accented file names are fragile.

## Download

Get the latest version from the [Releases page](https://github.com/localauthor/trouve/releases).
Unzip it and drag Trouvé to your Applications folder. Needs macOS 14 or later. This is an early
release, so use it at your own risk and keep backups. To search from Emacs too, see
[Searching from Emacs](#searching-from-emacs).

To see whether a newer version is out, choose **Trouvé ▸ Check for Updates…**. It asks GitHub only when you choose it.

## About this project

I built Trouvé for my own use, and it is shaped around the way I work. I'm not a developer.
Integrations with other apps and services are welcome as pull requests, but I can't promise
support, fixes or a quick review. You're also free to fork it and make it your own.

**Use it at your own risk.** Trouvé is an early version and comes with no warranty. It can move,
rename, tag and trash files, and write highlights into PDFs, when you ask it to. Keep backups of
anything you care about.

---

## Building the app

You only need this if you want to change the app; otherwise use the [download](#download).

You need macOS 14 (Sonoma) or later and Apple's **Command Line Tools**. Full Xcode isn't needed.
If you're not sure you have them, open **Terminal** and run:

```bash
xcode-select --install
```

(If it says they're already installed, you're fine.)

Then, in Terminal, download the code and run the build script:

```bash
git clone https://github.com/localauthor/trouve.git
cd trouve
./build.sh
```

The first build takes a minute or two. When it finishes you'll have **`build/Trouvé.app`**.
Open it with:

```bash
open build/Trouvé.app
```

You can also drag `Trouvé.app` into your Applications folder and open it from there like any other app.
After changing the code, run `./build.sh` again. Quit the app first.
`swift test` runs the tests. GitHub also builds and tests every pull request (`.github/workflows/checks.yml`).

To stop macOS asking for folder access again after every build, run `./make-signing-identity.sh`
once first (it makes a certificate in your own keychain).
If you have an Apple Developer ID certificate, `build.sh` uses that instead and you can skip this step.

The build is signed only for this Mac. If you copy `Trouvé.app` to another Mac, macOS will block it; build it there instead.

---

## Using it

| To… | Do this |
|---|---|
| Watch a folder | Click **+ Add Folder** at the bottom of the sidebar (or **File ▸ Add Folder…**, ⇧⌘O) |
| Stop watching a folder | Right-click it in the sidebar ▸ **Remove from Sidebar** (this doesn't touch the files) |
| Browse subfolders | Click the ▸ triangle next to a folder in the sidebar (or use the keys below) |
| See files | Click **All Files**, a folder or a subfolder. The list shows every file inside it, including deeper subfolders. |
| See several folders at once | ⌘-click folders in the sidebar to add or remove them, or ⇧-click (or ⇧↓ / ⇧↑) for a range. The list shows the files of all selected folders together. |
| Sort | Click a column heading (Name, Folder, Kind, Date Modified, Tags). Right-click the headings to hide or show columns; Folder shows the last two folders a file is in. Drag a divider to change a width; Hits, Kind and the dates stay narrow (point at a kind or date for the full one). |
| Search | ⌘F (or ⌘L), then type. Results update as you type, best matches first, with highlighted snippets. A search lists at most 2,000 files; when more match, the status bar says so. |
| Search with OR, NOT, phrases, NEAR | See **How search works** below |
| Save a search | While searching, click the bookmark in the search box (or **Edit ▸ Save Search…**, ⌘S). It appears under **Saved Searches** in the sidebar; click it to run it again. Right-click it to rename it, replace it with the current search, or remove it. |
| Add or remove tags | Right-click files ▸ **Tags…** (or ⌘T, or **Edit…** next to Tags in the preview). Tick or untick tags, or type a new one and press Return. With several files selected, a – means only some have that tag. These are real Finder tags. |
| Add a Finder comment | Click **Comments** in the file's details, type, and press Return (or click away; Esc undoes). Trouvé saves it through Finder, so Get Info shows it too; the first time, macOS asks whether Trouvé may control Finder. The search box finds words in comments; `comment:` looks only there. |
| Drag files to other apps | Drag files from the list into Finder, Mail, a document… |
| Watch a folder by dragging | Drag folders from Finder onto the sidebar. (Files dropped on the sidebar are ignored.) |
| Move files in | Drop files from Finder onto the file list to put them in the selected folder. As in Finder, files on the same disk are moved and files from another disk are copied; hold ⌥ to copy or ⌘ to move either way. ⌘Z undoes it. With no single folder selected, Trouvé asks which. Big copies run in the background; the status bar shows them. |
| Search from any app | A quick search panel opens over whatever you're doing. Its key is off at first: pick one, such as ⌥Space, in **Settings ▸ General**. It's also in **Go ▸ Quick Search**. |
| Search only some folders | Select the folder(s) in the sidebar, then choose **This Folder** (or **These Folders**) in the search box's menu. Or search first, then click a folder in the sidebar: the search moves there (All Files: back to all folders) until you clear it. |
| Clear the search | Esc, or the ⓧ in the search box |
| Move the preview | Use the two buttons at the right of the toolbar, or **View ▸ Preview Below File List** (⌥⌘P). Drag the line between list and preview to resize; the size is remembered. |
| Find the matches inside a PDF | While you search, the PDF in the preview highlights your search words and jumps to the first match. Use ‹ › above the PDF (or ⌘G / ⇧⌘G) to go through them. To find other words in that PDF, type them in the **Find in PDF** box above it (Return: next match; Esc: back to your search words). |
| Read and search the text of other files | Above the preview of a Word, EPUB, Org, RTF or text file, switch from **Preview** to **Text** to see its text as Trouvé indexed it (plain, no formatting). Your search words are highlighted the same way as in a PDF, with ‹ ›, ⌘G / ⇧⌘G and a **Find in Text** box. Trouvé remembers which one you picked. |
| Copy text from a PDF | PDFs open in a PDF viewer: drag across text and press ⌘C. (Other files use Quick Look, where copying may not work.) |
| Open a file | Double-click, or ⌘O |
| Show in Finder | ⇧⌘R, or right-click ▸ Reveal in Finder |
| Run your own quick actions | Right-click files or folders ▸ **Quick Actions**. It lists the Automator quick actions on your Mac that take those files, as Finder does; Trouvé comes with none. ⌘Z in Trouvé doesn't undo what an action changes. |
| Read without the rest | **View ▸ Reading View** (⌃⌥R, or the glasses in the toolbar): only the preview shows. The same again brings back the sidebar, list and details as they were (Esc doesn't). ⌃⌥S there shows or hides just the sidebar, ⌃⌥I just the details. ⌃N and ⌃P there scroll the preview instead of changing files (as they do after you click into the preview in the normal view); ⌘F there goes to the find box above the preview; ⌘L leaves Reading View and searches all folders. Each window has its own; Trouvé always opens in the normal view. |
| Exclude folders | **Trouvé ▸ Settings… ▸ Excluded Folders** |
| Start the index over | **Index ▸ Rebuild Index** |

### Reading shelves

**Reading** in the sidebar has your reading shelves: **Reading Now**, **Up next**, **Pile** and
**Shelf** to start with. A shelf's name is a Finder tag, so tagging a file in Finder (or Emacs)
puts it on the shelf too (capitals don't matter). A file is on one shelf at most. Trouvé only
changes files in your watched folders: one dropped from elsewhere is left alone, and you're told.

| To… | Do this |
|---|---|
| Put files on a shelf | Right-click ▸ **Reading Shelf** ▸ a shelf, or ⌃1, ⌃2… in shelf order (also in the **File** menu). Or drag them onto the shelf in the sidebar, or onto a shelf that's showing. The other shelves' tags come off. |
| Take files off | Right-click ▸ **Reading Shelf** ▸ **Take Off Reading Shelf** |
| Covers or a list | The **Covers / List** switch in the toolbar while a shelf shows. Covers are the first page of a PDF (or an EPUB's cover); other files show their icon. |
| Put a shelf in order | Drag covers (or rows in the list) before one another. A file tagged elsewhere goes at the end until you move it. |
| Add, rename or remove shelves | **Trouvé ▸ Settings… ▸ Reading**: each shelf's name and icon; drag to reorder. Renaming a shelf retags its files in your watched folders (after asking); removing one leaves its files' tags alone. Every database uses the same shelves. |
| Go back to where you were | A PDF in the preview opens at the page you were on last time Trouvé showed it. Details shows **Last page** (p. 214 of 838 · 3 days ago), and covers show it too. Only Trouvé's preview counts (not PDF Expert), and while you search the preview follows the matches instead, without remembering their pages. |

### BookOrbit ebooks

If you keep ebooks on a [BookOrbit](https://github.com/bookorbit/bookorbit) server, Trouvé can
show them next to your files. Only titles and authors are kept for searching, not the books' text; a book is downloaded only
to hand it to Readest.

| To… | Do this |
|---|---|
| Connect | **Trouvé ▸ Settings… ▸ BookOrbit**: the server's address and an API key (made in BookOrbit under **Settings ▸ You ▸ API keys**; a read-only key is enough to browse; opening books in Readest also needs its **Download books** permission, and linking a shelf to a collection needs a **Read and write** key). The key is kept in your keychain. |
| Keep it to some databases | **Settings ▸ BookOrbit ▸ Show BookOrbit in “…”** (on by default) applies to the database of the window you used last. Turned off, that database has no BookOrbit section and no ebooks on its shelves, in its searches or in quick search; nothing is taken off a shelf or a collection. `trouve-search` leaves ebooks out when every database it searches has it off. |
| Browse | The sidebar's **BookOrbit** section lists your Libraries, Smart Scopes and Collections. Click one to see its books as covers or a list (switch at the top right); the search box narrows them by title and author. The ↻ in the section header fetches the lists again. |
| Read a book | Double-click it (or ↩) to open it in Readest, or right-click ▸ **Show in BookOrbit** (the book's page, in your browser). A book Readest doesn't have yet is downloaded and handed to it first. |
| Put on a shelf | Right-click a book ▸ **Reading Shelf** ▸ a shelf. It appears on that shelf (and in All Folders searches, by title and author) next to your files; double-click opens it. It has no file, so Reveal, Tags, Rename and Trash don't apply; order it like any file. Kept in `bookorbit-shelf.json` (Application Support/Trouve); `trouve-search --shelf` lists these too. |
| Search | Trouvé keeps a copy of your whole BookOrbit library (titles and authors only, in `bookorbit-catalog.json`), refreshed at launch and by **Index ▸ Refresh BookOrbit**. Searches in All Folders find books by title or author, shelved or not (first those with every word in the title, then your files, then the other books); `name:` and `author:` narrow it, and `type:bookorbit` lists only ebooks. Quick search lists a couple of matching books too (⌥↩ reads, ⌘↩ shows in BookOrbit), and so does `trouve-search` (Emacs opens them in the BookOrbit reader). A shelved book BookOrbit no longer has is dimmed. |
| Keep a shelf in step with a collection | **Settings ▸ Reading**, the collection menu on a shelf's row (you make the collections in BookOrbit; the API key must be **Read and write**). Both ways: books you put on the shelf join the collection, and books added to or removed from it in BookOrbit join or leave the shelf when the lists refresh. The first time, both sides are merged. Each collection can have one shelf. BookOrbit's reading statuses are never used. |


| To… | Do this |
|---|---|
| Go to a page | **Go ▸ Go to Page…** (⌥⌘G), then a page number or the page's printed label (`xii`, `214`) |
| Save part of a PDF | Right-click a PDF ▸ **Save Pages as New PDF…** (or **File ▸ PDF**): tick chapters from its outline, or give a range by printed label or PDF page. Highlights and notes are left out unless you untick the box. Text and pictures are copied as they are, and the original isn't changed. |
| Add or change the outline | Right-click a PDF ▸ **Edit Outline…**, or choose **Edit Outline…** in the page badge's menu or **File ▸ PDF**. Go to a chapter in the preview, select its heading if you like, and click **Add at Current Page**; the arrows put an entry under the one above. Saved into the PDF like highlights, below. |
| Change the page labels | Right-click a PDF ▸ **Edit Page Labels…** (or **File ▸ PDF**): one row for each run of pages (say `i, ii, iii` from PDF page 2 and `1, 2, 3` from page 13). Saved into the PDF like highlights, below. |
| Highlight | Select text in the preview, then ⌃U (Edit ▸ Highlight Selection; change it in System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ App Shortcuts), or right-click ▸ **Highlight** (or **Highlight in** ▸ a colour: yellow, green, blue, pink) |
| Note on a highlight | Right-click the highlight ▸ **Add Note…** / **Edit Note…**; ⌘↩ or a click elsewhere saves, Esc cancels |
| Note on the page | Right-click ▸ **Add Note Here…**; click a note to read or change it |
| Remove one | Right-click it ▸ **Remove Highlight** / **Remove Note** |
| Copy them all | Edit ▸ **Copy Highlights and Notes**, or right-click files in the list, puts their highlights and notes on the clipboard, each with its page, as Markdown or Org (Settings ▸ General) |

These are standard PDF highlights and notes, saved into the file at once, so PDF Expert and
other apps show them. Trouvé adds them at the end of the file, as PDF Expert does, and never
rewrites what's already there; each change adds about 1 KB. Before replacing the file it checks
the new version (and runs `qpdf --check` if qpdf is installed); if anything's wrong, the file
is left as it was. The first time Trouvé changes a PDF, a copy of the original is kept for 30
days in `~/Library/Application Support/Trouve/Backups`. Encrypted, damaged, locked and
read-only PDFs aren't changed: the right-click menu says why. When another app saves the PDF,
the preview reloads where you were.

The last page and a shelf's order follow a file or folder you rename or move in Trouvé, not one
moved in Finder (its shelf tag goes with it, though). A watched folder is the exception: rename
or move it in Finder, and they follow.

### Databases

Each database has its own watched folders, index, smart folders and saved searches, kept in
`~/Library/Application Support/Trouve/Databases/<Name>.trouvedb`.

| To… | Do this |
|---|---|
| Switch database | Click the database's name at the top of the sidebar, or **File ▸ Database** (⌃⌘1…9) |
| Open a database in its own window | **File ▸ Database ▸ Open in New Window**, or hold ⌥ while choosing one |
| Make, rename or delete one | **File ▸ Database ▸ New Database…** / **Manage Databases…** (deleting moves it to the Trash; the files in its folders stay where they are) |
| Search every database | Choose **All Databases** in the search box's menu, or **Edit ▸ Search All Databases** (⌥⌘F). Each result shows which database it's in. |

A database is indexed while a window shows it. The main one (first in the list, "Default"
until you rename it) is always indexed while Trouvé runs, so Emacs search stays current.
It can be renamed but not deleted.

### Keyboard shortcuts
All of these can be changed in **Trouvé ▸ Settings… (⌘,) ▸ Shortcuts**:
- To add a key, click **+** next to an action and press the key combination you want (Esc cancels).
- To remove a key, click the ⓧ on it.
- **Restore Defaults** puts everything back.
- If you give an action a key that another action already uses, the key is taken away from that action, and a note tells you.

| Action | Default keys |
|---|---|
| **In the sidebar** | |
| Next / previous folder | ↓ / ↑ · ⌃N / ⌃P |
| Unfold folder (press again: go into its first subfolder) | → · ⌃F |
| Fold folder (press again: go to its parent) | ← · ⌃B |
| Unfold / fold everything inside | ⌥→ / ⌥← |
| **Anywhere in the window** | |
| Go to parent folder | ⌘↑ |
| Next / previous folder (e.g. from the file list) | ⌥⌘↓ / ⌥⌘↑ |
| Go to All Files | ⌘0 |
| Move to sidebar / file list | ⌘1 / ⌘2 |
| Move to next / previous pane (sidebar → list → search box) | Tab / ⇧Tab |
| **In the file list** | |
| Next / previous file | ⌃N / ⌃P (↓ / ↑ always work too); after clicking into the preview and in Reading View, ⌃N / ⌃P scroll it |
| Quick Look | Space, or ⌘Y (↑ ↓ keep working while it's open) |
| Rename | Return, then type the new name in the list and press Return (Esc cancels; the extension stays as it is). ⌘Z undoes a rename |
| Move to Trash (never deleted outright; ⌘Z puts it back) | ⌘⌫ |

A few notes:
- **Inside a PDF** (after clicking into it), keys like Space and the arrows scroll the PDF. Only ⌘ shortcuts and Tab are used by Trouvé there.
- **In the search box,** only shortcuts that use ⌘ (plus Tab) work. That way ⌃F, ⌃B and the arrows still move the cursor in the text, and ↓ jumps into the file list.
- **Moving through files:** ↑ and ↓ in the file list are fixed. They're the list's own keys. ⌃N and ⌃P work the same way.
- **⌘F after clicking into a PDF or text preview** goes to the find box above it; ⌘L always goes to the search box.
- **⌘F in Reading View** goes to the find box above the preview. If the file has none (an ebook, or Quick Look), it leaves Reading View for the search box.
- **Several folders selected:** the folder keys move from the folder you clicked last and select just one folder again.
- **Menu shortcuts are fixed:** ⇧⌘O (add folder), ⌘F (search, or find in the preview you clicked into), ⌘L (always search, also from the preview and Reading View), ⌘G / ⇧⌘G (next / previous match in the preview), ⌘S (save search), ⌘O (open), ⌘Y (Quick Look), ⌘T (tags), ⇧⌘R (reveal), ⌃⌥R (Reading View), ⌃⌥S (sidebar), ⌃⌥I (details) and ⌥⌘P (preview position).
- **System shortcuts win.** Some keys belong to macOS, like ⌃↑ (Mission Control) and ⌃← / ⌃→ (switching desktops). Those never reach the app, and Settings warns you if you pick one.

### How search works
- Every word you type must appear somewhere in the file's name, path, Finder tags, Finder comment or text.
- The word you're still typing matches the start of words: `transl` finds *translation* and *translator*. After you type a space, that word must match exactly. A `*` at the end does the same on purpose: `transl*`.
- Accents on Latin letters are ignored: `kosice` finds *Košice*, `resume` finds *résumé*. In Greek and Cyrillic, type the accents.
- In languages written without spaces (Chinese, Japanese, Thai…), a word in the middle of a sentence usually isn't found.
- There's no stemming: `run ` (with a space after it) doesn't find *running*. Use `run*` to find both.

You can also combine words. **Operators are typed in CAPITALS**, so a lowercase *or* or *not* is just a word.

| Type | Finds files… |
|---|---|
| `kafka translation` (or `kafka AND translation`) | with both words |
| `translation OR translator` | with either word |
| `kafka -draft` (or `kafka NOT draft`) | with *kafka* but not *draft* |
| `-draft` | without *draft* |
| `"short story"` | with these words next to each other, in this order |
| `kafka NEAR prague` | with both words at most 10 words apart |
| `kafka NEAR/3 prague` | …at most 3 words apart |
| `(kafka OR kleist) prague` | parentheses group things |
| `tag:urgent`, `tag:"to read"` | with that tag |
| `name:report` | with *report* in the file name |
| `text:kafka` | with *kafka* in the text (not just the name or folder) |
| `comment:walden` | with *walden* in the Finder comment |
| `path:teaching` | inside a folder called *teaching* (anywhere in the path) |
| `-tag:old` | without that tag |
| `type:pdf`, `type:org,md` (or `ext:`) | of these file types (also `word`, `text`, `md`, `html`, `rtf`, which cover their variants) |
| `-type:epub` | not of this type |
| `folder:reading` | folders instead of files: those whose name or path has the words (names first). Return opens one in the sidebar, or in Finder if it isn't in a watched folder. Words only; no operators. App only |
| `after:2024`, `after:2024-03-15`, `after:30d` | modified on or after that date (or 30 days ago; also `w`, `m`, `y`) |
| `before:2023-06`, `before:1y` | modified before that date |

- OR holds tighter than the space: `kafka translation OR translator` means *kafka* and (*translation* or *translator*).
- NEAR works between single words or quoted phrases, not groups.
- If a search can't be run (for example `kafka OR -draft`), the status bar says why.
- `type:`, `after:` and `before:` work alone too: `type:pdf after:30d` lists the PDFs changed in the last month, newest first.
- Emacs (`trouve-search`) understands exactly the same searches.
- Words with punctuation inside count as a phrase: `e-mail` finds *e-mail* and *e mail*.

### What gets indexed
- **Text is read from:** PDF, EPUB (with title and author), plain text and Markdown (and other text formats), RTF, Word (.doc/.docx), OpenDocument text and HTML. All other files can still be found by name, folder path and tags.
- **Skipped:** hidden files, system files, applications, and `node_modules` and `__pycache__` folders are skipped. So is anything inside an excluded folder.
- **Files over 100 MB:** listed by name, but their text isn't read. PDFs and EPUBs are always read, however big.
- **Long documents:** only the first 50 million characters of each file are indexed (about 25,000 book pages).
- **Files that are only online** (iCloud, Dropbox and the like): Trouvé doesn't download them to index them. They're found by name, folder path, tags and comment, and their text is read once they're downloaded. The preview has a **Download** button instead of downloading by itself; opening one, or Quick Look, downloads it too. If the download is removed later, the text stays searchable.
- **PDFs without text** (scans) or with a password: listed, but their text can't be searched. The file's details say so. Text recognition (OCR) in another app makes a scan searchable. To list them all, make a smart folder with the rule **PDF Text is missing** (**+** next to Smart Folders in the sidebar). It also finds scans where only a cover sheet or a notice has text, and a PDF leaves it once its text is there.
- **Keeping up to date:** the index updates by itself when files change, and only changed files are read again. When the app starts, it catches up on anything that changed while it was closed.

The index is stored in `~/Library/Application Support/Trouve/`.
To start the index over, choose **Index ▸ Rebuild Index**. Don't delete the folder: it also holds
your databases' watched folders, smart folders and saved searches, and your reading shelves. If
one of those files can't be read, Trouvé tells you, keeps it with “-unreadable” in its name and
starts a new one; the index stays as it is.

### Permissions
The first time you watch a folder inside Documents, Desktop or Downloads, macOS asks whether Trouvé may access it. Click **Allow**.

---

## Searching from Emacs

The app comes with a command-line search, `trouve-search`, at
`Trouvé.app/Contents/Helpers/trouve-search` (`build.sh` also puts a copy in `~/.local/bin`).
It searches the index
read-only (safe while Trouvé is indexing), with the same syntax as the search box:

    trouve-search "short story" -draft           # one line per file: path, kind, pages, excerpts
    trouve-search --page paper.pdf "short story" # first page with a match
    trouve-search --file paper.pdf "short story" # every match in one file
    trouve-search --render 12 paper.pdf p.png "short story" # draw page 12, matches highlighted
    trouve-search --db Teaching kafka            # another database (the name Trouvé shows)
    trouve-search --all kafka                    # every database
    trouve-search --list-dbs                     # the databases' names, the main one first
    trouve-search --shelf "up next"              # a reading shelf: path, kind, pages, last page, label, when
    trouve-search --list-shelves                 # the shelves' names

Without `--db` or `--all` it searches the main database. With `--all` or several `--db`, each
line gets a fifth field: the databases the file is in (a file in several is listed once).
Databases that aren't open in Trouvé are searched too, read-only; they aren't indexed until
you open them, so their results can be out of date.

That includes `type:pdf`, `-type:epub`, `after:30d` and `before:2023` (see **How search works**).
Each excerpt has its page number for PDFs: Trouvé separates PDF pages with a form feed in
the index (PDFs indexed before that are read again once, in the background).

[`emacs/consult-trouve.el`](emacs/consult-trouve.el) puts it in the minibuffer. You don't need
to build anything:

1. Put Trouvé in your Applications folder, open it and add the folders you want to search.
2. Install the [consult](https://github.com/minad/consult) package in Emacs (28.1 or later).
3. Save `consult-trouve.el` in a folder of its own. The copy that matches your download is in
   the release's **Source code** archive, in `emacs/`.
4. Add this to your Emacs configuration, with that folder:

```elisp
(use-package consult-trouve
  :load-path "~/.emacs.d/consult-trouve"
  :commands (consult-trouve consult-trouve-shelf))
```

It finds `trouve-search` by itself: on your PATH or in `~/.local/bin`, else inside Trouvé in
`/Applications` or `~/Applications`. If the app is somewhere else, set `consult-trouve-program`.
If you built from source, you can point `:load-path` at the repository's `emacs` folder.

`M-x consult-trouve` shows results as you type, grouped by file, with up to 5 matching lines
each. It searches the main database, or those in `consult-trouve-databases` (a list of names,
or `'all`); `C-u M-x consult-trouve` asks which (several allowed, or All), and then each
file's title shows the databases it's in. `p SPC`, `o SPC`, `e SPC`, `d SPC` narrow to PDFs, Org, EPUB, Word. Picking a line in a PDF opens it in your Mac's
default PDF app; text files open in Emacs at that line; other files open in their default app.

In PDF Expert and Preview a PDF also opens at the matching page. Emacs presses Go to Page
there, so it needs Accessibility permission the first time. Other PDF apps just open the file
(see `consult-trouve-page-apps` to add one). To use an app other than the default, name it:

```elisp
(setq consult-trouve-pdf-app "PDF Expert")
```

`C-l` on a result lists every match in that file and previews each as you move: the page for a
PDF, the passage for a text file. `C-M-v`/`C-M-S-v`, Shift with an arrow key or the trackpad scroll
the preview; `C-=`/`C--` (or with ⌘, or a pinch) zoom a PDF page, and `C-0` fits it to the window.
`C-l` again goes back to the search.

`M-x consult-trouve-shelf` asks for a shelf and lists its files (in the order you put them)
with their last page; picking a PDF opens it, at that page in PDF Expert or Preview.

## Asking Claude about your library

With this connector you can ask a question in the [Claude desktop app](https://claude.com/download),
and Claude looks for the answer in your files: it searches in several wordings, reads the pages that
look promising, and answers with quotes and page numbers. Trouvé itself has no AI in it and works
the same without this.

1. Run `./build-connector.sh`. It makes `build/Trouve.mcpb`.
2. Double-click that file, or drag it into the Claude app.
3. Choose the folders Claude may search (you can change them later in Claude's settings, under
   Extensions).

Then ask, for example: “In my library, who reads Dickinson's volcano poems as being about geography?”

- **Privacy:** the passages and pages Claude looks up are sent to Claude as part of your
  conversation. Files outside the folders you chose can't be searched or read, and no other
  database is used than the main one. Your files stay where they are and nothing is changed.
- **Limits:** it searches by words, as Trouvé does, so it can miss things: “I found nothing” isn't
  proof that nothing is there. Check quotes before you cite them. Scans without text can't be
  searched (a smart folder with **PDF Text is missing** lists them).
- After an update of Trouvé that changes the index or the search, make the file and install it again.

The connector is `trouve-search --mcp FOLDER...`, a local server for the [Model Context
Protocol](https://modelcontextprotocol.io), so other assistants that support it can use it too.

## The code (in `Sources/Trouve/`)

| File | What it does |
|---|---|
| `TrouveApp.swift` | Starts the app; window, menus, keyboard shortcuts, big Quick Look panel |
| `AppModel.swift`, `WindowState.swift` | The app's "brain": open databases and settings; each window's selection, list, search and file actions |
| `ContentView.swift` | Arranges the panes (preview right or below) and tracks which pane has the keyboard |
| `SidebarView.swift` | Left pane: All Files, the folder tree, saved searches; folders can be dropped here |
| `FolderTree.swift` | Which subfolders each folder has, and which are unfolded |
| `Shortcuts.swift` | Keyboard shortcuts: the list of actions, their default keys, and the code that catches key presses |
| `WindowState+Navigation.swift` | What each keyboard action does (moving through folders, folding, switching panes) |
| `FileListView.swift` | Middle pane: table (rows can be dragged out), search box, status bar |
| `InlineRename.swift` | Editing a file's name in place, in the list and the cover grid |
| `TagEditor.swift`, `TagChoices.swift` | Adding and removing Finder tags, and the Tags window |
| `Reading.swift` | Reading shelves: placing files, the sidebar rows, the cover grid, remembering the last page |
| `ReadingSettings.swift` | Settings ▸ Reading: adding, renaming (and retagging) and ordering shelves |
| `BookOrbitClient.swift` | BookOrbit's API: lists, books, covers, and the fingerprint Readest opens a book by; the API key in the keychain |
| `BookOrbit.swift` | The BookOrbit settings, lists and books for every window; opening a book in Readest or the browser |
| `BookOrbitViews.swift` | The sidebar's BookOrbit section, the covers of a list, Settings ▸ BookOrbit |
| `FinderComment.swift` | Reading Finder comments, and saving them through Finder |
| `SavedSearches.swift` | Saved searches: storing them, running them, the sidebar rows |
| `PreviewPane.swift` | Preview pane (right or below): Quick Look preview and file details |
| `PDFFind.swift` | Highlighting search matches inside a PDF preview |
| `PDFReading.swift` | The preview's PDF view: Go to Page, and the Highlight and note commands |
| `PDFMarks.swift` | Highlights and notes in the preview: the menus, the note editor, saving, watching the file |
| `TextPreview.swift` | The Text view of other files, and highlighting search matches in it |
| `FindBar.swift` | The find bar above a PDF or text preview |
| `SettingsView.swift` | Settings window: Shortcuts and Excluded Folders tabs |
| `WatchedFolder.swift` | Remembering watched folders (security-scoped bookmarks) |
| `Indexer.swift` | Background indexing: finds new/changed/deleted files |
| `FileText.swift`, `TextNote.swift` | Files whose text can't be read or searched (online-only, scanned…), and the line in the details that says so |
| `OnlineOnlyPreview.swift` | The Download button shown instead of the preview of an online-only file |
| `TextExtractor.swift` | Pulls text out of PDF, EPUB, Word, RTF, HTML, text files |
| `FolderWatcher.swift` | Listens for file changes (FSEvents) |
| `UpdateCheck.swift`, `Releases.swift` | Trouvé ▸ Check for Updates…: comparing this version with the newest release on GitHub |
| `QueryParser.swift` | Turns what you type (OR, NOT, NEAR, "phrases", tag:…) into a database search |
| `IndexDatabase.swift` | The SQLite full-text index (FTS5) |
| `PassageFinder.swift` | Finds a search's words in a text and the passages around them (for `trouve-search` and the connector) |
| `LibraryConnector.swift` | What Claude can do with your library: search it and read pages, only in the folders you chose |
| `HighlightExport.swift` | A PDF's highlights and notes as Markdown or Org |
| `PDFObjects.swift`, `PDFStructure.swift`, `PDFUpdate.swift` | A small PDF reader and the appending writer that saves highlights and notes, with its checks and backups |
| `PendingSaves.swift` | Saves that quitting waits for (highlights, notes, comments) |
| `KeptFile.swift` | Reading Trouvé's own JSON files (settings, shelves), and setting aside one that can't be read |
| `SQLiteConnection.swift` | Small helper for talking to SQLite |

Other files: `Package.swift` (build settings), `Info.plist` (app name and permissions text), `build.sh` (makes the .app), `release.sh` (makes the signed and notarized download, with `Trouve.entitlements`) and `build-connector.sh` (makes the connector for the Claude app, from `Connector/manifest.json`).

## License

Copyright © 2026 Grant Rosson.

Trouvé is free software, released under the [GNU General Public License, version 3](LICENSE).
It comes with no warranty.
