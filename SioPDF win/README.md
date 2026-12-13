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

## Languages and document formats

Choose a language on first launch or from the **Language** menu. The menu and common controls are translated into Turkish, Russian, Korean, Japanese, Simplified Chinese, Georgian, Arabic, Spanish, French, and German. Arabic uses a right-to-left interface. Some messages use English.

With LibreOffice installed, **File → Open File** imports DOCX, DOC, WORD, ODT, RTF, and TXT as PDF copies. **File → Export As** saves editable text to those formats. TXT and RTF exports work without LibreOffice. Text exports reflow the text and omit the original PDF layout and graphics. Keep the complete project with **File → Save**.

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

Choose **Help → Check for Updates**. Save any open PDF before installing. App updates replace SioPDF's application code in place. A release that changes the Electron runtime requires running Windows Setup. See the macOS project's **RELEASING.md** for the shared publishing workflow.

## Install from Windows Terminal

Open PowerShell and run the commands below. They download the public 1.3.2 installer, verify its SHA-256, and open the setup wizard.

```powershell
$setup = Join-Path $env:TEMP ("SioPDF-1.3.2-" + [guid]::NewGuid().ToString("N") + ".exe")
Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/Kur0sio/SioPDF/releases/download/v1.3.2/SioPDF-Windows-x64-Setup.exe" -OutFile $setup -ErrorAction Stop
if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne "F56049B9AD432F63D4C245AF7AD5980177145BEECA128A0A4CE150DFD6D824E6") { throw "SioPDF installer checksum mismatch." }
Start-Process -FilePath $setup
```

The reusable installer script is `scripts/install-siopdf.ps1`. The file `packaging/winget/Kur0sio.SioPDF.yaml` is a local WinGet manifest. It can be used with `winget install --manifest .\packaging\winget\Kur0sio.SioPDF.yaml` on a machine that allows local manifests.
