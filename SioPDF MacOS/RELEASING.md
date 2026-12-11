# Publish SioPDF updates

Both apps check the public [FolioPDF GitHub releases](https://github.com/Kur0sio/FolioPDF/releases). They check on launch at most once a day and ask before installing. Users can check anytime under **SioPDF → Check for Updates** on macOS or **Help → Check for Updates** on Windows.

## First release with the updater

On macOS, use the DMG for a **SioPDF.app** bundle in Applications. On Windows, run **SioPDF-Windows-x64-Setup.exe** for the renamed executable and shortcuts. The existing updater accepts the new version through the same feed. Local files use the SioPDF name. The upload staging script restores the historical asset names expected by installed updaters.

The update signature confirms that SioPDF downloaded a release you signed. macOS Gatekeeper and Windows SmartScreen use their own publisher trust systems. The initial builds are ad hoc signed on macOS and unsigned on Windows.

## Publish your next update

1. Make your changes, then choose a new version number. To publish **1.2.1**, run the following on your Mac.

   ```sh
   mac="$HOME/new programs /SioPDF/c/outputs/SioPDF MacOS"
   win="$HOME/new programs /SioPDF win"
   version=1.2.1

   /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$mac/Info.plist"
   /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$mac/Info.plist"
   (cd "$win" && npm version "$version" --no-git-tag-version && npm ci)
   ```

2. Build both copies and sign the release manifest. This needs Node.js 22.13 or later, Xcode command-line tools, and NSIS (`brew install makensis` on macOS). The script reads your signing key locally and writes the four release files under `release/v1.2.1`.

   ```sh
   cd "$mac"
   node scripts/prepare-release.cjs "$version" "$win"
   ```

3. Commit and push the source changes you want to share. The macOS project may be checked out at a detached commit. Check `git status --short --branch` before choosing a branch. Change `main` in the command below if the source for this release is on another published branch.

4. Prepare the GitHub upload files from the macOS project. The printed folder contains the exact asset names expected by the updater and copies of the installers.

   ```sh
   upload="$(node scripts/stage-release-upload.cjs "$version")"
   open "$upload"
   ```

   Create a GitHub release tagged **v1.2.1**, drag in the files from that upload folder, and set it as the latest release. You can also upload with GitHub CLI after signing in with `gh auth login`.

   ```sh
   gh release create "v$version" "$upload/"* \
     --repo Kur0sio/FolioPDF --target main --latest \
     --title "SioPDF $version" --notes "Describe what changed in this release."
   ```

5. Open a copy of the preceding version and choose **Check for Updates**. Save any open PDFs before installing. After SioPDF restarts, check the version by choosing **Check for Updates** again. Publish a higher version to correct a release, since apps reject older version numbers.

The Windows in-app update replaces the application code while keeping the installed Electron runtime. When you change the Electron version, SioPDF directs users to Windows Setup for that release. New versions of the macOS app replace the entire app bundle.

Keep a secure backup of `~/.config/folio-pdf/release-key.pem`. The release script reads that key and the apps contain its matching public key. If the private key is lost, existing installations will need a new initial build with a new public key.
