# Building Liquid Engine

Use an Apple silicon Mac running macOS 26 or later. Run the commands below from the repository root.

## Local build

Install Xcode or Command Line Tools with Swift 6.3 and the macOS 26 SDK or newer. Put stable Rust with Cargo, Python 3 and the Arm64 .NET 10 SDK on your `PATH`. The Steam helper was tested with .NET SDK 10.0.405.

```sh
./build.sh
open "Liquid Engine.app"
```

The first build needs access to GitHub and NuGet. The scripts check SHA-256 digests for DepotDownloader and Sparkle, restore locked NuGet packages and build the Rust library offline. See [Third-party components](ThirdParty/README.md) for the Steam helper dependencies.

The build replaces the previous `Liquid Engine.app` in the repository root. It leaves `/Applications` untouched. The app uses an ad hoc code signature and has no Apple notarization. macOS may block a downloaded copy on first launch. Local builds and tests require no release key or Apple developer account.

## Tests

Run these in a logged-in macOS session after building.

```sh
./test.sh --app --mcp --photo-fit-only
./Tests/updates.sh
```

The first command runs the default suite plus isolated app, MCP and offscreen photo layout tests. The updater test uses the cached Sparkle archive, a temporary app and a disposable key. It checks manual update defaults and rejection of modified feeds and ZIPs without installing an update.

For interactive testing, `./test.sh --desktop --spaces` creates temporary desktop and full-screen windows. `./test.sh --live` contacts Steam and Pinterest.

## Release signing

For an existing release channel, restore the original Ed25519 key at `~/.liquid-engine-release/ed25519.key`. Set permissions to `0700` on the directory and `0600` on the file. Compare the output of `swift Scripts/UpdateKey.swift --public` with `SUPublicEDKey` in [Info.plist](Info.plist).

For a new fork, run `swift Scripts/UpdateKey.swift --create` and put the printed **public key** in `SUPublicEDKey`. The command reuses an existing key. If you already sign another channel on this Mac, a separate local account keeps the keys independent. Give the fork its own bundle identifier and `SUFeedURL`. Update the identifier checks in `build.sh` and `Scripts/appcast.sh`, and the repository name in `Scripts/appcast.sh`.

Keep an encrypted offline backup of the private key. Never commit it, print it or include it in a release. This configuration requires signed feeds and archives and disables automatic key rotation. If the key is lost, existing installations need a manually distributed build that trusts the new public key.

## Publish a release

1. In `Info.plist`, set `CFBundleShortVersionString` to a new three-part version and increase `CFBundleVersion`. Sparkle compares build numbers. Version `1.0.0` uses build `15`.
2. Build and test as above. Then run the packaging commands below on the signing Mac.

   ```sh
   ./Scripts/package.sh
   ./Scripts/appcast.sh
   ./Scripts/appcast.sh --verify
   ```

3. Publish a GitHub Release tagged `v<version>` with the DMG for first installs, the ZIP for Sparkle and both SHA-256 files from `Release/`. Keep the ZIP filename exactly as generated, for example `Liquid-Engine-1.0.0-arm64.zip`.
4. Once the ZIP is publicly downloadable, commit the generated `appcast.xml` to the root of `main`. Preserve its exact bytes, including line endings. Editing the XML or repacking the ZIP invalidates the signature.
5. On a test Mac with an older updater-enabled build, choose **Liquid Engine → Check for Updates…**, confirm the installation and verify that the app relaunches at the new version. Automatic checks and downloads default to off.

The scripts only prepare local files. To verify a published release offline, use the matching `Info.plist` and signed `appcast.xml`, place the downloaded ZIP in `Release/` and run `./Scripts/appcast.sh --verify`. This checks both signatures with the public key before extracting and checking the app bundle.
