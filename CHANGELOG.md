# Changes

What's new in each release. `release.sh` copies the section for the version you give it into
the release's notes, so add that section (`## 0.4`, say) before releasing.

## 0.5

- Fixed: in Details, **Last page** and **Pages** could appear a moment late and push the tags down just as you clicked one.
- Right-click a PDF ▸ **Save Pages as New PDF…** makes a separate PDF from chapters you tick or a range of pages, for a class, say. It leaves out highlights and notes unless you want them, keeps the printed page numbers, and doesn't touch the original.
- Right-click a PDF ▸ **Edit Outline…** adds an outline (the chapters in the page badge's menu) to a PDF that has none, or changes the one it has. Select a heading in the preview and its words become the title. It's also in the page badge's menu and **File ▸ PDF**; the badge now has a menu on every PDF.
- **Help ▸ Trouvé Help** (⌘?) opens a window that lists the search syntax and the keyboard shortcuts, including the ones you've changed. It works offline.
- Fixed: over a PDF the pointer was a hand everywhere. It's now a text cursor over text and an arrow elsewhere, as in Preview.
- In the page badge's outline menu, a tooltip appears only for a title too long to show in full.
- Tidier menus: **Go to Page…** and Back and Forward in PDF are now in the **Go** menu, and Save Pages, Edit Outline and Edit Page Labels are under **File ▸ PDF**. PDF commands are grayed out when no PDF is showing. The right-click submenu **Reading** is now **Reading Shelf**, as for ebooks.
- Fixed: after you renamed a file, nothing was selected and the preview was empty. The renamed file now stays selected.
- A PDF no longer flashes its first page before opening at the page you were on.
- Changed how the sidebar's **Tags** section folds, after a crash when its heading was clicked. Its arrow is now always shown, next to the heading.
- Fixed: a file or folder with an accent in its name could stay in the list under its old name after another app renamed, moved or deleted it.

## 0.4

- ⌃N and ⌃P scroll the preview once you've clicked into it. In Reading View they always do, instead of moving to another file in the hidden list.
- Rename files where they are, as in Finder: press Return (or choose **Rename…**) and the name is selected in the list, ready to type over. Return keeps it, Esc cancels. **Edit ▸ Undo** (⌘Z) gives the old name back.
- Fixed: changing only the capitals of a name (notes to Notes) was refused.
- Renaming edits only a file's name: the extension is shown beside it and stays as it is (change it in Finder).
- Right-click a PDF ▸ **Edit Page Labels…** changes the page numbers it shows (i, ii, iii for a preface, 1 from the first chapter). They're saved into the PDF the way highlights are, without rewriting what's in it.
- The right-click menu of files is grouped: opening and finding them, then organizing them, then what's inside a PDF, then the Trash. The cover grid's is in the same order.
- Right-click files or folders ▸ **Quick Actions** runs your own Automator quick actions, the ones Finder would offer for them.
- Smart folders have a new rule, **PDF Text is missing**, that lists the PDFs to run through text recognition (OCR): those with no text, and scans where only a cover sheet or a notice has some. A PDF leaves the folder once its text is there. Details now says so for the second kind too.
- Fixed: some PDFs, many of them from JSTOR, were searchable only up to a certain point, often just the cover sheet. Trouvé finds them and reads them again by itself, once.
- **Ask Claude about your library:** a connector for the Claude desktop app lets Claude search the folders you choose, read the pages it finds and answer with quotes and page numbers. It's separate from the app: `./build-connector.sh` makes it (see the README).
- With a BookOrbit list open, ⌘⌫, ↩, Space and the File menu no longer act on a file selected in the list behind it. The file is selected again when you go back.
- The Tags window (⌘T) saves only the tags you change in it, so tags just added or removed in Finder stay that way.
- Tags you add or remove show in the details at once, not only after you select the file again.
- If Trouvé can't read a database's settings, your shelves or your shelved ebooks, it keeps the file under another name and tells you, instead of saving over it. The index is kept too.
- A search in All Databases keeps the selected file and its preview when files change.
- Searching no longer waits while the hits of a common word are counted, and quick search shows its results at once.
- Files dropped on the list are moved or copied in the background, so a big copy no longer freezes the window.
- While you search, the PDF preview stays where you scrolled to instead of jumping back to the first match, also when another app saves the PDF.
- A note you're typing in a PDF is saved when you click elsewhere or quit (Esc or Cancel discards it), and so is a comment in the details. Quitting waits until highlights, notes and comments are saved, and a highlight that couldn't be saved is always reported.
- Editing a note made in Acrobat changes the text Acrobat shows, too.
- Last pages and the order of your shelves follow a folder you rename in Trouvé, and are saved even while the index is being compacted. They're now in a small file of their own (`reading.sqlite`, beside the index).
- A watched folder that's renamed or moved in Finder is noticed right away, not at the next launch.
- If a database can't be opened, Trouvé says why instead of quitting unexpectedly.
- A shelf linked to a BookOrbit collection keeps its books if BookOrbit sends only part of the collection.
- Emacs: turning to a page stops if the PDF app isn't in front, instead of typing into another app. Update `consult-trouve.el` to get this.
- Text and Quick Look previews show the changes when another app saves the file (an org file you edit in Emacs, say). The text stays where you scrolled to.
- Selecting some damaged PDFs no longer crashes Trouvé.
- Files no longer drop out of the index when their drive is disconnected just after one of them changed.
- Next and Previous Match show the match about a third of the way down the preview, instead of against its top or bottom edge. A match that's already comfortably in view doesn't move the page.
- While you type in a comment or in the find box above the preview, the cursor no longer moves to the search box when the list updates.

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
