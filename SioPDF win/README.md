# SioPDF for Windows

This Windows port uses Electron for the desktop window, PDF.js for rendering and text selection, and pdf-lib for writing PDFs. It runs locally.

## Run on Windows

1. Run `SioPDF-Windows-x64-Setup.exe` on a 64-bit Windows PC.
2. Choose an installation folder. The default is `%LOCALAPPDATA%\Programs\SioPDF`.
3. Choose whether to create a desktop shortcut, then install. Use the optional taskbar instructions on the last page to pin SioPDF through Windows.

Setup creates a Start menu shortcut and registers SioPDF in **Settings → Apps → Installed apps**. Uninstalling leaves your PDFs and stored signatures in place. Windows may show a publisher warning because the installer is unsigned.

## Main features

- Open recent PDFs or start a new writable document. Add, delete, or drag page thumbnails to reorder pages.
- Type directly on writable pages. The document scrolls as you type. Press Enter at the end of a full page to continue on a new one.
- Highlight text and draw with the pen. Change colors or pen width and use the eraser in click or drag mode.
- Add, move, resize, and format text boxes. Right-click an added text box to open the formatting toolbar. Click printed boxes and circles to mark or clear them.
- Place and resize photos, crop them, or select a background color to remove. Save several named signatures from a drawing, an image, a PDF page, or a PSD with a saved composite.
- Save a PDF that opens in other readers and reopen it in Folio to continue editing. For editable saves, Folio embeds its working data and original PDF in the output file.

## Differences from macOS

- Editing original page text creates an editable visual replacement. The existing PDF text remains embedded, and Folio's added text currently exports as an image appearance. These edits should never be used for redaction.
- Original text editing needs a selectable text layer. Scanned pages are viewable, with no built-in OCR on Windows.
- Encrypted PDFs are viewable with a password. Editing and saving encrypted PDFs are unavailable.
- Imported PDF pages can be rotated before adding markup. Writable pages stay in their writing orientation.

## Build or run from source

Install Node.js 22.13 or later. Open this project in a terminal and run:

```sh
npm ci
npm start
```

Run `npm run package:windows` to create the Windows x64 installer and ASAR update asset under `dist`. Install NSIS and put `makensis` on PATH first. Packaging can run on Windows or macOS and downloads the Electron runtime on the first build.

## App updates

Choose **Help → Check for Updates**. Save any open PDF before installing. App updates replace Folio's application code in place. A release that changes the Electron runtime requires running Windows Setup. See the macOS project's **RELEASING.md** for the shared publishing workflow.
