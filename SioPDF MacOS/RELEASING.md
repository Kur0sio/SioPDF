# Publish SioPDF updates

Both apps check [SioPDF GitHub releases](https://github.com/Kur0sio/SioPDF/releases). They check at most once a day on launch and ask before installing. Users can also choose **SioPDF → Check for Updates** on macOS or **Help → Check for Updates** on Windows.

SioPDF 1.3.0 and later use the SioPDF updater filenames. Version 1.2.0 uses the legacy filenames and reaches the same repository through GitHub's redirect. Publish both signed feeds on the same release to support direct upgrades from either version.

## Build and publish

1. Set the macOS and Windows app versions. Install the Windows build dependencies with `npm ci`. The packaging commands also need the Xcode command-line tools and NSIS (`brew install makensis` on macOS).

   ```sh
   mac="$HOME/new programs /SioPDF/c/outputs/SioPDF MacOS"
   win="$HOME/new programs /SioPDF win"
   version=1.3.1

   /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$mac/Info.plist"
   /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$mac/Info.plist"
   (cd "$win" && npm version "$version" --no-git-tag-version && npm ci)
   ```

2. Build the installers and signed update assets. This command uses the existing release key and writes the release to `../release/v1.3.1`. The optional third argument specifies a separate release root for a rebuild.

   ```sh
   cd "$mac"
   node scripts/prepare-release.cjs "$version" "$win"
   ```

3. Commit and push the source changes for the release. Open the verified upload folder.

   ```sh
   upload="$(node scripts/stage-release-upload.cjs "$version")"
   open "$upload"
   ```

4. Create a GitHub release on `Kur0sio/SioPDF` tagged **v1.3.1**. Attach every file from the upload folder and mark the release as latest.

   | Used by | Assets |
   | --- | --- |
   | SioPDF 1.3.0 and newer updaters | `siopdf-updates.json`, `SioPDF-macOS.zip`, `SioPDF-Windows-x64.asar` |
   | SioPDF 1.2.0 updater | `folio-updates.json`, `Folio-PDF-macOS.zip`, `Folio-PDF-Windows-x64.asar` |
   | Manual installs | `SioPDF.1.3.1.Installer.dmg`, `SioPDF-Windows-x64-Setup.exe`, `SioPDF-Windows-x64-Web-Setup.exe` |

   The Web Setup downloads the full Setup EXE and verifies its SHA-256. Keep the generated EXEs together on the release.

   ```sh
   gh release create "v$version" "$upload/"* \
     --repo Kur0sio/SioPDF --target main --latest \
     --title "SioPDF $version" --notes "Describe what changed in this release."
   ```

5. On each platform, open copies of 1.2.0 and 1.3.0 and choose **Check for Updates**. Verify each offers 1.3.1, installs successfully, and opens as 1.3.1.

The Windows in-app updater replaces the application code and keeps the installed Electron runtime. A release that changes the Electron version directs users to Windows Setup. The macOS updater replaces the app bundle in place.

Keep a secure backup of the existing `~/.config/folio-pdf/release-key.pem`. Both feeds use its signature, and installed apps verify it with the same public key. The update signature is separate from macOS Gatekeeper and Windows SmartScreen publisher trust.
