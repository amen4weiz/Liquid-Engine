# Design a wallpaper with AI

Choose a background in **Library → Downloaded**, then open **… → Edit → AI**. You can paste a design from a chat or connect an assistant through the built-in Model Context Protocol (MCP) server. Both workflows produce editable layers.

**Importing replaces the layers and effects in the editor and keeps your framing.** Press ⌘Z to undo. Review the result on your background before choosing **Apply** to change your desktop.

## Try a design

Copy this JSON into **AI → Chat → Paste JSON**. It places a clock and date in the upper left with a sparse layer of stars behind them.

```json
{
  "version": 1,
  "name": "Evening sky",
  "base": { "vignette": 0.18 },
  "layers": [
    {
      "type": "digital", "x": 0.22, "y": 0.24, "style": "rounded",
      "fontSize": 84, "color": "#FFF4DB", "showDate": true,
      "captionColor": "#D8E8FF", "backgroundOpacity": 0
    },
    { "type": "stars", "intensity": 0.16, "flicker": 0.45, "seed": 42 }
  ]
}
```

For more examples, download [Polar Night](Examples/Polar-Night.json) or [Blue Hour](Examples/Blue-Hour.json) and open it with **AI → Chat → Choose File…**.

## Use a chat

1. In **AI → Chat**, click **Copy Prompt** and paste it into your preferred chat. Add a request such as “Keep the right side clear for the subject. Place a small analog clock above the horizon.”
2. To show the background, use **Copy Frame** if available and attach it separately. Copy the prompt first because the frame replaces the clipboard contents.
3. Copy the single JSON object from the reply and click **Paste JSON**. If validation fails, give the assistant the error and ask for a corrected object.

The prompt includes the display dimensions, design instructions, and an example. **Include my layer settings and text** is off by default. Turning it on adds your design settings and text, excluding photo layers and file paths. A copied frame includes the cropped background without layers or widgets. Your chat provider receives what you send.

## Connect an MCP client

Open the installed app and choose **AI → MCP → Copy JSON** or **Copy TOML**. Merge the `liquid-engine` entry into your client’s MCP configuration and restart the client. The client launches the bundled helper over standard input and output (`stdio`). Its usual path is `/Applications/Liquid Engine.app/Contents/MacOS/LiquidEngineMCP`. Copy the configuration again if you move the app.

| Tool | Arguments | Result |
| --- | --- | --- |
| `liquid_guide` | `{}` | Supported fields, ranges, and a complete example |
| `liquid_validate` | One `design` object | Validation result without saving |
| `liquid_preview` | One `design` object | Static 960 × 600 PNG on a sample landscape |
| `liquid_create` | One `design` object | A new Inbox draft and its ID |

## Agent workflow

Start with `liquid_guide`. Pass the design as an object, for example `{"design":{"version":1,"layers":[]}}`. Validate it and show the preview. Call `liquid_create` only when the user asks to save a draft. Each call creates a separate file.

Use UTF-8 JSON up to 256 KiB with at most 48 layers, including up to 6 particle layers. The first layer is on top. Layer centers use `x` and `y` from 0 to 1, measured from the top left. Use plain text without code, links, or paths. Add photos manually in the editor.

## Drafts and privacy

Open **AI → Inbox**, click **Refresh**, then **Open** next to the design. The Inbox holds up to 500 JSON files in `~/Library/Application Support/Liquid Engine/Studio/Inbox/`. Use the trash icon to remove drafts.

The [MCP tools](MCP/Server.swift) cannot apply a design or read your wallpaper, desktop, arbitrary files, or account sessions. The assistant sees the data you share and the tool results. See [Privacy](PRIVACY.md) and [Liquid Engine](README.md).
