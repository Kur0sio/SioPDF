# SioPDF

SioPDF is a free, open-source desktop PDF editor for macOS and Windows. Edit text in place, mark up documents, add images and signatures, and organize pages. Start with an existing PDF or create a writable document from scratch.

## Download and install

| Platform | Download | Installation |
| --- | --- | --- |
| macOS 13 or later | [Download DMG](https://github.com/Kur0sio/SioPDF/releases/download/v1.3.2/SioPDF.1.3.2.Installer.dmg) | Open the disk image and drag **SioPDF** into **Applications**. |
| Windows (64-bit) | [Download Windows Setup](https://github.com/Kur0sio/SioPDF/releases/latest/download/SioPDF-Windows-x64-Setup.exe) | Run Setup and choose an install location. You can also create a desktop shortcut. |

The current macOS build is not notarized, and the Windows installer is unsigned. macOS Gatekeeper can block first launch, and Windows may show an unknown publisher warning.

[Browse releases](https://github.com/Kur0sio/SioPDF/releases)

### macOS via Homebrew

Add the SioPDF tap and trust its cask once.

```bash
brew tap kur0sio/siopdf https://github.com/Kur0sio/SioPDF.git
brew trust --cask kur0sio/siopdf/siopdf
```

Then install SioPDF.

```bash
brew install --cask siopdf
```

### Windows via WinGet

Use Windows Setup while the [WinGet 1.3.2 submission](https://github.com/microsoft/winget-pkgs/pull/503944) is under review. Once the package is published, install it from PowerShell with the following command.

```powershell
winget install --id Kur0sio.SioPDF --exact
```

## What you can do

- **Edit and format text.** Add movable, resizable text boxes. Use the formatting bar or right-click controls to change the font, size, color, alignment, or list style.
- **Write new pages.** Type directly on writable pages. The view follows your cursor, and pressing Return or Enter on the last writable line adds a new page.
- **Mark up documents.** Highlight text, draw with an adjustable pen, erase annotations, and mark or clear printed answer boxes and circles.
- **Place images and signatures.** Move, resize, or crop photos and remove their backgrounds. Save multiple named signatures by drawing or importing them, then insert them into other PDFs.
- **Organize pages.** Add and delete pages, drag sidebar thumbnails to reorder them, and enter an exact zoom percentage.

The macOS editor uses AppKit and PDFKit, with a bundled qpdf helper for original-text edits. The Windows port uses Electron, PDF.js, and pdf-lib. On Windows, original-text edits are visual replacements and the underlying text remains embedded. Keep sensitive text out of PDFs you share by using a dedicated redaction tool. See the [Windows documentation](SioPDF%20win/README.md) for more platform differences.

## Run from source

Clone the repository.

```bash
git clone https://github.com/Kur0sio/SioPDF.git
cd SioPDF
```

### macOS

Install the Xcode Command Line Tools, then build and open the app from the repository root.

```bash
cd "SioPDF MacOS"
./scripts/build-app --open
```

To use Xcode, extract `SioPDF.xcodeproj.zip` in the macOS source folder, open the extracted project, and run the **SioPDF** scheme.

### Windows

Install Node.js 22.13 or later, then run the following from the repository root.

```powershell
cd "SioPDF win"
npm ci
npm start
```

See the [Windows build instructions](SioPDF%20win/README.md#build-or-run-from-source) for packaging the installer.

## Report an issue

Include the SioPDF version, your operating system version, and the steps to reproduce the issue. If it only happens with a specific PDF, attach a sample with personal information removed. 

[Open a GitHub issue](https://github.com/Kur0sio/SioPDF/issues/new)

## License

SioPDF is released under the [MIT License](LICENSE). Third-party components retain their own licenses.
