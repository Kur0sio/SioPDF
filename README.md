# Sio PDF

Sio PDF is a native Swift app for macOS. It uses AppKit for the interface and Apple's PDFKit to read and write PDFs. Its bundled PDF helper uses qpdf to preserve form fields, page references, and encryption.

## Download SioPDF App

- [Download for macOS (.dmg)](https://github.com/Kur0sio/SioPDF/releases/download/1.2.0/SioPDF.1.2.0.Installer.dmg)
- [Download for Windows (.exe)](https://github.com/Kur0sio/SioPDF/releases/download/1.2.0/SioPDF-Windows-x64-Setup.exe)

## Install SioPDF
### Install on macOS

With [Homebrew](https://brew.sh):
```bash
brew tap kur0sio/siopdf https://github.com/Kur0sio/SioPDF.git
brew trust --cask kur0sio/siopdf/siopdf
```
Then install SioPDF:
```bash
brew install --cask siopdf
```
### Install on Windows

with PowerShell:
```powershell
winget install --id Kur0sio.SioPDF --exact
```

## Release Note 1.2.0

1. Fixed Bugs and Lags
2. Mark and clear checkboxes in PDF tables across multiple pages.
3. Type directly on writable pages. The view follows your cursor, and pressing Return on the last writable line adds a new page.
4. Reorder or delete pages from the sidebar, and enter an exact zoom percentage in the bottom bar.
5. Updater was add for future releases.

## Run from Xcode

1. Open `SioPDF.xcodeproj`.
2. Select the **SioPDF** scheme and **My Mac** as the run destination.
3. Press **⌘R** to build and launch the app. The project and the VS Code build use the same files in `Sources/SioPDF`.

## Run from VS Code

1. Open this folder in Visual Studio Code.
2. Press **⇧⌘B** to run **Sio PDF: Build and Run**. The task builds, signs, and opens `dist/Sio PDF.app`.
3. Open a PDF with **⌘O**, choose one from **Recent PDFs**, or click **Create New PDF** to start with a writable page.

Building requires Apple's Command Line Tools for Xcode. If they are missing, install them with `xcode-select --install`. You can also run `./scripts/build-app --open` from the project directory.

## Read and edit

- Browse page thumbnails, type a page number in the footer, or zoom using the toolbar. Use **⌘F**, enter a search term, and press **Return**. Use **⌘G** and **⇧⌘G** to step through the results.
- Click the highlighter and choose a color. Select text to highlight it. Click **Pen**, adjust the stroke width below the color swatches, and choose a color. The dot previews the width at the current PDF zoom. Drag to draw. Click either tool's icon again to turn it off. Use **Note** to place a note, then click its icon in **Select** to read it.
- Click the eraser icon and choose **Erase by Click** to remove one annotation at a time, or **Erase by Drag** to hold and sweep across multiple annotations. Use **Delete Photo** in the photo menu to remove a photo. Click the eraser icon again to return to **Select**.
- Choose **Text**, pick a color, and click the page. Type in the transparent box with the dashed outline and press **Return** or click outside to finish. Press **Escape** to cancel. Click the **Text** icon again to return to **Select**.
- In **Select** or **Text**, click a text box to select it. Drag the box to move it, its side handle to change the width and wrap the text, or its corner handle to resize both the box and the font. Double-click to edit. Clear the text and commit the edit to delete the box.
- Use the formatting row to set a text box's style, font, size, bold, italic, underline, strikethrough, or alignment. With no box selected, the settings apply to the next text box. The toolbar arrows undo and redo edits.
- Right-click an added text box in **Select**, **Text**, or **Edit** to open a floating toolbar with font, size, color, emphasis, alignment, lists, and clipboard controls. In **Edit**, you can also right-click original page text. Press **Return** or click outside to apply the edit.
- Click **Bulleted List** or **Numbered List** in the formatting row. Type one item per line. Use **Shift-Return** for the next item and **Return** to finish the list.
- Click the photo icon, choose an image, and click **Open Photo**. Click the PDF page to place it. Drag the photo to move it or drag its corner to resize it. Right-click the photo or select it and click the three dots above it. Choose **Edit Photo** to crop it or remove its background, or choose **Delete Photo** to remove it.
- Click the **Signature** icon or right-click the PDF page. Draw a signature or import one from an image such as a PNG, a PDF page, or a Photoshop PSD with a saved composite. For a PDF with multiple pages, enter the source page number and press Return. Crop around the signature, then click **Continue**. Name the signature and save it on this Mac. Choose a name under **Insert Signature** to reuse it.
- Choose **Edit** in the toolbar or **Edit > Edit PDF Text** in the menu, then click page text, a fillable text field, or a text box to edit it in place. Press **Return** to apply the edit or **Escape** to cancel it. Arabic text edits use right-to-left layout. Folio uses OCR on image-only pages, including Arabic when supported by the installed macOS version. Changed page text stays searchable. Formatting can use nearby space when available.
- Click **New Page** beside **Pages** in the sidebar to add a writable page after the current page. Type directly on the page. The view follows your typing, and Return on the last writable line inserts the next page. Click anywhere in the writing area to resume typing, or choose a toolbar tool to switch to markup. Drag page thumbnails to reorder them, or select a page and click **Delete Page** in the sidebar.
- Use the **Page** menu or the toolbar’s ellipsis to rotate, reorder, insert, or delete pages.
- Use **⌘Z** and **⇧⌘Z** to undo and redo edits. Press **⌘S** to save or **⇧⌘S** to save a separate copy.

Sio prompts for the document password when needed and enables the operations allowed by the PDF. Saving an edited encrypted document preserves its original passwords and permissions.

The universal helper in `Resources/QPDF` runs on Apple silicon and Intel Macs. Its source and rebuild script are in `scripts/pdf-helper`. The build script accepts the unpacked qpdf 12.4.2 and libjpeg-turbo 3.1.2 source directories and requires CMake and the Xcode command-line tools.
