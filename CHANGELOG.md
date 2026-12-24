# Changes

What's new in each release. `release.sh` copies the section for the version you give it into
the release's notes, so add that section (`## 0.4`, say) before releasing.

## 0.4

- Smart folders have a new rule, **PDF Text is missing**, that lists the PDFs to run through text recognition (OCR): those with no text, and scans where only a cover sheet or a notice has some. A PDF leaves the folder once its text is there. Details now says so for the second kind too.
- Fixed: some PDFs, many of them from JSTOR, were searchable only up to a certain point, often just the cover sheet. Trouvé finds them and reads them again by itself, once.
- **Ask Claude about your library:** a connector for the Claude desktop app lets Claude search the folders you choose, read the pages it finds and answer with quotes and page numbers. It's separate from the app: `./build-connector.sh` makes it (see the README).
- With a BookOrbit list open, ⌘⌫, ↩, Space and the File menu no longer act on a file selected in the list behind it. The file is selected again when you go back.
- The Tags window (⌘T) saves only the tags you change in it, so tags just added or removed in Finder stay that way.
- Tags you add or remove show in the details at once, not only after you select the file again.
- If Trouvé can't read a database's settings, your shelves or your shelved ebooks, it keeps the file under another name and tells you, instead of saving over it. The index is kept too.
- A search in All Databases keeps the selected file and its preview when files change.

## 0.3

- BookOrbit can be turned off for a database (Settings ▸ BookOrbit): no sidebar section there, and no ebooks on its shelves or in its searches. Nothing is taken off a shelf.
- **Check for Updates** (Trouvé menu): says whether a newer version is out and opens its download page. It only checks when you choose it.
- The quick search shortcut is now off until you pick one in Settings ▸ General, so a new install claims no system-wide key. If you already use Trouvé, ⌥Space or your chosen key stays as it was.
- Files that are only in iCloud, Dropbox or the like are no longer downloaded for indexing. They're found by name, the preview shows a Download button, and their text becomes searchable once they're downloaded.
- A file that can't be opened is tried again at the next launch, instead of staying unsearchable.
- Details in the Info Pane now say when a file's text isn't searchable: a scan, a password-protected PDF, or a file that's only online.
- The Tags window (⌘T) lists ticked tags first.
- Files dropped on the list from another disk are now copied, not moved, as in Finder. Hold ⌘ to move them.
- Emacs: PDF results now open in your Mac's default PDF app. It goes to the matching page in PDF Expert and Preview; other apps just open the file, and Emacs shows the page number. Update `consult-trouve.el` to get this.

## 0.2

- **Copy Highlights and Notes** (Edit menu, or right-click a PDF): puts them on the clipboard with page numbers, as Markdown or Org (Settings ▸ General).
- The command-line search for Emacs, `trouve-search`, now comes inside the app, so you no longer need to build it.
- Emacs: press `C-l` on a result to list every match in that file, with a preview you can scroll and zoom.
- Emacs: clearer group titles, a fix for `name:` searches, and `NEAR` searches now mark only the places where the words are close together.

To get the Emacs changes, update `consult-trouve.el` too.

## 0.1

The first release.
