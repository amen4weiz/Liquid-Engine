# Accounts, permissions and verification

[English overview](README.md) · [Объяснение на русском](README.ru.md) · [中文说明](README.zh-Hans.md)

Liquid Engine 1.0.1 runs on your Mac. Local images, videos, the editor, Core ML upscaling and included wallpapers work without an account. There is no Liquid Engine account service, analytics endpoint or developer-operated relay in this source tree. Steam, Pinterest, GitHub and their content providers receive the requests made to their services, including normal connection information such as your IP address.

This page describes the published code. It is not an independent security audit. An ordinary desktop app can access files available to your macOS user. Install only software you trust.

## What the Keychain dialog means

Steam login is optional. Only scan the QR code displayed by a copy you trust after **you** click **Sign In to Steam**. Check the [Steam mobile app](https://store.steampowered.com/mobile) before approving. Never share a QR screenshot, a session token or an exported Keychain item.

A QR login authorizes a session. The refresh token can be reused to access Steam as you. The app uses that access for Workshop subscriptions, favorites and downloads. Treat the token like a password, even if you have Steam Guard enabled.

| Step | What this build does | Inspect |
| --- | --- | --- |
| Sign in | A separate modified DepotDownloader helper uses SteamKit to request a QR challenge and communicate with Steam. There is no Steam password field in the app. | [Helper entry point](Steam/LiquidMain.cs), [pinned upstream build](Scripts/steam.sh) |
| Transfer the session | The app and helper exchange session data over local process pipes. The command line contains the operation and, for downloads, the item ID. The patch disables the helper’s ordinary account-file storage. | [SteamBridge](Sources/SteamBridge.swift#L83-L103), [download process](Sources/Downloads.swift#L86-L102), [helper patch](Steam/prepare.py) |
| Remember the login | The app encodes the login name and token in the value of one [generic password item](https://developer.apple.com/documentation/security/ksecclassgenericpassword) labelled **Liquid Engine — Steam**. The query specifies service `local.liquidengine.wallpapers.steam` and account `session`. It requests a single match. Keychain sync is not enabled by this code. | [Keychain lookup, save and delete](Sources/SteamKeychain.swift) |
| Reopen the app | The app tries to read that same item. A changed ad hoc signature or a locked Keychain may result in another permission prompt. If saving fails, the new session works in memory until you quit. | [Restore and save](Sources/SteamAccount.swift#L39-L89) |
| Sign out | **Settings → Steam → Sign Out of Steam** requests deletion of that item. An error means deletion may not have succeeded. Other Steam clients and downloaded wallpapers stay in place. | [Sign out](Sources/SteamAccount.swift#L99-L114) |

**If you don't recognize a request, deny it.** A genuine macOS Keychain dialog may request your Mac login or keychain password. Never enter your Steam password into that dialog. See [Apple’s explanation of Keychain access](https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26).

To inspect the entry yourself, open **Keychain Access** on your Mac and search for `Liquid Engine — Steam` or the service identifier above. You can check its attributes without revealing the secret. If necessary, quit Liquid Engine and delete just this item. Deleting a local copy does not revoke a remote session. If you suspect someone has the token, review authorized devices in Steam and deauthorize unrecognized sessions.

## Steam data outside sign-in

- The [library scanner](Sources/Library.swift) looks for Wallpaper Engine content in Steam libraries and the folders you add. The app stores source paths and project preferences locally.
- The [Workshop browser](Sources/Workshop.swift) sends searches and filters to Steam. Preview images may come from content delivery networks. Signed-in lists and downloads use Steam services through the helper.
- When viewing public favorites without connecting an account, [SteamFavorites](Sources/SteamFavorites.swift) can read `Steam/config/loginusers.vdf` to identify the latest local profile. It uses the Steam ID, display name and most-recent flag to select the public page. This route does not sign in as the Steam client. Steam receives the profile ID and requests for item details.

## Pinterest

The [Pinterest tab](Sources/Pinterest.swift) opens Pinterest in a dedicated, persistent WebKit profile. Signing in happens on the site. Its cookies and website data persist across launches. Like any embedded browser, this involves trusting the host app as well as the website.

When you enable [rotation](Sources/PinRotation.swift), the [background loader](Sources/PinFeedLoader.swift) loads your home feed using that profile. The app [reads image candidates and Pin links](Sources/PinFeed.swift) from the page. These visits can affect recommendations. The [photo downloader](Sources/PinMedia.swift) restricts quick image requests to `https://i.pinimg.com` and disables cookie storage and sending on those requests. Browsing and sign-in still use the website’s own cookies.

The [rotation cache](Sources/PinHistory.swift) retains the five most recent photos. The [selection pool](Sources/PinPool.swift) keeps short image fingerprints for up to 256 recent entries to reduce repeats. The app can store a source Pin ID with a photo. [Like](Sources/PinMenu.swift) saves a copy and requests a [reaction](Sources/PinReaction.swift) through the signed-in page only when clicked. **Add to Library** keeps a local copy without a reaction.

**Sign Out of Pinterest on This Mac…** clears the app’s Pinterest website data. This does not delete downloaded images or undo reactions on Pinterest. Follow the [Pinterest terms](https://policy.pinterest.com/en/terms-of-service) and use only content you have permission to use.

## Local files and AI tools

The main data folder is `~/Library/Application Support/Liquid Engine/`. Deleting the app alone leaves this folder, preferences, website data and Keychain entries on the Mac. Back up files you want to keep before removing anything.

| Location under that folder | Contents |
| --- | --- |
| `431960/` | Workshop downloads managed by Liquid Engine |
| `Pinterest/` | Photos saved to your library |
| `PinRotation/` | Recent auto-rotation photos and their order |
| `Studio/Inbox/` | JSON drafts created by the local MCP server |

The [MCP tools](MCP/Server.swift) communicate over standard input and output. They can render a sample, validate designs and put drafts in the inbox. They offer no command to read account sessions, capture the desktop or apply a wallpaper. An external AI service will see whatever you share with it. See [AI.md](AI.md).

## Updates

The [updater](Sources/Updates.swift) uses [Sparkle](https://sparkle-project.org/documentation/). Automatic checks and downloads are off by default. **Check for Updates…** fetches the [signed appcast](https://raw.githubusercontent.com/amen4weiz/Liquid-Engine/main/appcast.xml) and available releases are hosted on GitHub. [Info.plist](Info.plist) contains the public Ed25519 key, feed URL and verification settings. The updater verifies the feed, bundle identity and ZIP signature before extracting the archive. Installation replaces the app bundle after confirmation.

## Verify a download

Download both the DMG and its `.sha256` file from [the 1.0.1 release](https://github.com/amen4weiz/Liquid-Engine/releases/tag/v1.0.1). Run this in the folder containing both files.

```sh
shasum -a 256 -c Liquid-Engine-1.0.1-arm64.dmg.sha256
```

Check the installed bundle from Terminal with the following command. Adjust the path if you installed it somewhere else.

```sh
codesign --verify --deep --strict --verbose=2 "/Applications/Liquid Engine.app"
```

A matching checksum shows that the file matches the published digest. Someone able to replace both files could change both values. The ad hoc signature checks local integrity and does not establish a verified developer identity. This release has no Apple notarization. Published source code alone cannot prove which code a binary contains. You can [inspect and build the tagged source](BUILDING.md) and review the [third-party components](ThirdParty/README.md) before signing in.
