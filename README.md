# Liquid Engine

English · [Русский](README.ru.md) · [简体中文](README.zh-Hans.md)

**Turn your Pinterest home feed into a rotating Mac wallpaper.** Liquid Engine picks a random photo every five minutes, even while you work on another desktop. Keep the ones you like, edit them, or switch to live wallpapers from Steam Workshop.

[Download 1.0.1 for Apple silicon](https://github.com/amen4weiz/Liquid-Engine/releases/download/v1.0.1/Liquid-Engine-1.0.1-arm64.dmg) · [Release and checksums](https://github.com/amen4weiz/Liquid-Engine/releases/tag/v1.0.1) · [Privacy](PRIVACY.md) · [Build from source](BUILDING.md) · [AI and MCP](AI.md)

Requires macOS 26 or later. Drag **Liquid Engine.app** from the DMG to **Applications**. Try one of the four included videos or add a photo. Both work without an account.

> **Before you open it**
>
> This release has an ad hoc signature and has not been notarized by Apple. macOS may block the first launch. Check the [download and source](PRIVACY.md#verify-a-download) before deciding whether to run it. You can also build it yourself.

## Why does macOS ask for access to a password?

**Steam sign-in is optional. Liquid Engine has no Steam password field.** Choosing **Sign In to Steam** starts a [Steam Guard QR sign-in](https://store.steampowered.com/mobile). Only approve a login you started and recognize. Approval gives the app a reusable Steam session. Treat it as sensitive.

macOS calls the saved session a [generic password item](https://developer.apple.com/documentation/security/ksecclassgenericpassword). The app requests **one Keychain entry**, labelled **Liquid Engine — Steam**. It contains your Steam login name and a refresh token so you can reopen the app without scanning a QR code every time. The lookup is scoped to service `local.liquidengine.wallpapers.steam` and account `session`. It does not enumerate your saved passwords.

- **If a prompt appears**, check the app and item name. Deny an unexpected request. The system can ask again at launch or after an update. [Apple explains these permissions](https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26).
- **To remove the saved login**, choose **Settings → Steam → Sign Out of Steam**. Check for any Keychain deletion error. To revoke access remotely, review authorized devices in Steam.
- **To check the code**, follow the [QR helper](Steam/LiquidMain.cs), [session transfer](Sources/SteamBridge.swift), [Keychain query](Sources/SteamKeychain.swift) and [sign-out logic](Sources/SteamAccount.swift). The [privacy guide](PRIVACY.md) covers the helper, local Steam profile, Pinterest cookies and network requests.

## Make Pinterest your wallpaper

1. Open **Pinterest** and sign in on the Pinterest website for personalized recommendations.
2. Select **Auto-Rotate → Wallpapers from Your Feed**. Pick an interval from one minute to three hours. The app loads more recommendations in the background and skips recently seen images.
3. Close the window. The menu bar icon stays available for **Next Pinterest Photo**, **Like**, **Full Size** and pause.

| What you want | What to do |
| --- | --- |
| Keep the whole photo visible | Leave **Full Size** on. A blurred copy fills the margins. Turn it off to crop to the screen. |
| Keep a photo privately | Pick it in **Recent Photos → Add to Library**. The rolling cache keeps five photos, including the current wallpaper. Saved copies stay in your library. |
| Like the original Pin | Click **♡ Like**. This saves a copy and tries to send a reaction through the signed-in Pinterest page. If the site doesn't confirm, check the Pin. Without a Pin link, only local saving is available. |
| Choose a photo yourself | Hover over it in the feed. Use the monitor button to apply it or the crop button to open the editor. |

Rotation works across Spaces and full-screen apps. Sleep, screen lock, manual pause and active power restrictions can suspend it. If the feed has no new photos, the current one stays until the next attempt. Applying another wallpaper manually or starting a playlist stops rotation.

Automatic rotation never likes or saves Pins to a board. Loading the feed can affect recommendations. The integration uses the website, so changes to Pinterest can affect availability. Follow [Pinterest’s terms](https://policy.pinterest.com/en/terms-of-service) and respect creators’ rights.

## Library and live wallpapers

Browse **Workshop** by name, link, ID, type or tag. **Library** brings together downloads, subscriptions and favorites. A download runs in the background and the latest wallpaper you selected is applied when ready. Workshop downloads require a Steam account that owns Wallpaper Engine. You can also import an existing `steamapps/workshop/content/431960` folder.

| Format | Playback |
| --- | --- |
| Photos and videos | Still images, the first frame of a GIF, and muted video loops. H.264 or HEVC in MP4 or MOV is recommended. |
| Wallpaper Engine scenes | Selected layers, clocks, particles, lights, masks and motion from `scene.pkg` and `scene.json`. Some effects are approximations. SceneScript and custom shaders are unsupported. Some scenes show a still image or embedded video. |
| Web and Windows projects | Selected local HTML wallpapers with network access blocked. Windows executable wallpapers cannot run. |

Clicking another window on the same desktop keeps video playing. Switching to another Space or full-screen app pauses video. Adjust frame rate, resolution, particle budget and pointer tracking in **Settings → Graphics**.

## Edit by hand or with an assistant

Open a downloaded wallpaper’s **…** menu and choose **Edit**. Position clocks, dates, text and shapes, adjust colors, add weather and pointer effects, or upscale a photo locally using Core ML.

[![Polar Night clock design](Examples/Polar-Night.png)](Examples/Polar-Night.json)

*Polar Night, a [sample design](Examples/Polar-Night.json) you can import into the editor.*

For an AI assistant, start with [AI.md](AI.md). The bundled **LiquidEngineMCP** server accepts version 1 JSON designs over standard input and output. Use `liquid_guide`, `liquid_validate` and `liquid_preview` before `liquid_create`. Creating a draft puts it in the local inbox for review. The user chooses when to apply it.

## Language and updates

Choose English, Russian or Simplified Chinese in **Settings** and relaunch. The default follows your Mac.

Select **Liquid Engine → Check for Updates…** to check GitHub. [Sparkle](https://sparkle-project.org/documentation/) verifies the signed feed and update archive. After you confirm, it replaces the installed app and relaunches it. Your library and settings live outside the app bundle. Automatic checks and downloads are off by default.

Liquid Engine is an independent project. [Third-party components](ThirdParty/README.md) · [Build and test instructions](BUILDING.md) · [Steam Subscriber Agreement](https://store.steampowered.com/subscriber_agreement/)
