# Liquid Engine 1.0.0

[English](README.md) · [Русский](README.ru.md) · 简体中文

在 Mac 上把 Pinterest 首页推荐设为自动轮换壁纸。Liquid Engine 会打乱照片顺序，默认每 **5 分钟**换一张。切换窗口、滑到其他桌面、进入全屏幕应用或关闭主窗口，轮换都会继续。

适用于搭载 Apple 芯片、运行 macOS 26 或更高版本的 Mac。[下载 1.0.0](https://github.com/amen4weiz/Liquid-Engine/releases/tag/v1.0.0) · [隐私说明](PRIVACY.md) · [从源码构建](BUILDING.md)

> 此版本使用临时签名（ad hoc），未经 Apple 公证。macOS 可能会阻止首次打开。请核对下载来源，或按[构建指南](BUILDING.md)自行构建。

## 开启 Pinterest 自动轮换

1. 将 `Liquid Engine.app` 移到“应用程序”文件夹并打开。进入 **Pinterest** 标签页，在 Pinterest 网站上登录即可使用个性化推荐。
2. 点按 **自动轮换**，打开 **首页推荐壁纸** 旁的开关。应用会立即尝试换上第一张照片。你可以调整间隔，也可以从菜单栏的山峰图标选取 **下一张 Pinterest 照片**。
3. 要保留某张照片，在 **最近的照片** 中选中缩略图并点按 **添加到壁纸库**。轮换缓存只保留最近 **5 张**照片，包含当前壁纸。成功换上第六张时会删除最早的一张，壁纸库中的副本会保留。

菜单栏中还有两个常用选项。

- **♡ 点赞** 会将照片存储到壁纸库，并尝试用当前 Pinterest 账户给原始 Pin 图点赞。如果网站未确认，请选取 **前往 Pinterest 确认…**。找不到原始链接时，只能存储到壁纸库。自动轮换本身不会点赞或收藏 Pin 图。
- **完整显示**（Full Size） 默认开启。照片按原始宽高比完整显示，空白区域用同一张照片的模糊背景填充。关闭后会裁剪照片以填满屏幕。若你已在编辑器中调整构图、放大或视差，则以项目设置为准。

应用会在本机保存最近 256 张照片及其来源的简短指纹，用于减少重复。若推荐中只有看过的照片，当前壁纸会保留到下次尝试。手动设置其他壁纸或启动播放列表会关闭 Pinterest 轮换。睡眠、锁屏和启用的节能限制会暂停下载。退出应用会恢复系统壁纸。

## 壁纸库与 Steam 创意工坊

无需登录 Steam 即可使用本地照片、视频和内置壁纸，或按标题、链接、ID 和标签浏览 **创意工坊**。已有 Wallpaper Engine 项目时，可直接添加项目文件夹或 `steamapps/workshop/content/431960` 目录。

要查看 **壁纸库 → 已订阅** 和 **收藏夹**，可用手机上的 Steam Guard 扫描应用显示的二维码。只确认你本人发起的登录请求。从创意工坊下载需要该账户拥有 Wallpaper Engine。下载在后台排队，最后选中的壁纸会在下载完成后自动应用。

### 为什么 macOS 会请求访问密码？

Liquid Engine 不要求输入 Steam 密码。登录后，应用会尝试把登录名和会话令牌存储在 macOS 钥匙串的 **Liquid Engine — Steam** 项目中（服务 `local.liquidengine.wallpapers.steam`，账户 `session`）。应用使用该令牌恢复登录、读取订阅和收藏夹，以及下载创意工坊壁纸。请勿分享令牌。选取 **设置 → Steam → 退出登录 Steam** 可删除本机的这条钥匙串记录。

macOS 将这条记录归为[通用密码](https://developer.apple.com/documentation/security/ksecclassgenericpassword)，因此启动或更新后可能再次提示授权。[钥匙串查询](Sources/SteamKeychain.swift)只读取上述服务与账户匹配的一条记录，不会列举其他已存密码。若请求与预期不符，请拒绝授权并核对应用和项目名称。可参阅 [Apple 的钥匙串权限说明](https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26)。

[Steam 辅助程序](Steam/LiquidMain.cs)通过[本地进程管道](Sources/SteamBridge.swift)交换登录信息。若写入钥匙串失败，本次会话仅保留在内存中。[退出登录](Sources/SteamAccount.swift)时请留意删除错误。如需远程撤销访问权限，请在 Steam 中检查已授权设备。

## 编辑与兼容性

从 **壁纸库 → 已下载 → … → 编辑** 打开编辑器。你可以调整构图和颜色，添加时钟、日期、文字、图形、粒子和视差。小尺寸照片可在 Mac 上用 FSRCNN 放大。也可在 **AI** 面板中导入 JSON，或通过本地 MCP 服务器让助手生成草稿。预览使用示例背景，应用前由你确认。详见 [AI 与 MCP 指南](AI.md)。

| 壁纸类型 | 支持范围 |
| --- | --- |
| 照片和视频 | GIF 只显示第一帧。视频静音循环播放，推荐使用 H.264 或 HEVC 编码的 MP4、MOV 文件。 |
| Wallpaper Engine 场景 | 支持部分 `scene.pkg` 和 `scene.json` 项目。部分效果为近似实现，不执行 SceneScript 或项目中的自定义着色器。有些场景只能显示静态画面或内嵌视频。 |
| 网页与程序 | 支持部分本地 HTML 项目，无法加载网络资源。无法运行 Windows 程序壁纸。 |

视频壁纸在切换到其他桌面或全屏幕应用时暂停，返回后继续播放。在同一桌面切换窗口不会暂停视频。可在 **设置 → 图形 → 高级…** 中分别调整帧率、照片分辨率、粒子数量和指针跟踪频率。

## 语言、更新与隐私

- **语言** 支持简体中文、英语和俄语。在 **设置** 中更改语言后，请退出并重新打开应用。
- **更新** 可从 **Liquid Engine → 检查更新…**（Check for Updates…）手动启动。Sparkle 默认关闭自动检查和自动下载，安装更新前会征求你的同意。
- **网络与账户** Pinterest 使用独立的 WebKit 配置。开启轮换后，应用会通过此配置载入首页，这些访问可能影响推荐。照片从 `i.pinimg.com` 单独下载，不附带登录 Cookie。使用在线内容时，请遵守 [Pinterest 服务条款](https://policy.pinterest.com/en/terms-of-service)和 [Steam 订户协议](https://store.steampowered.com/subscriber_agreement/)，并尊重创作者的版权。

有关本地数据与网络请求，请参阅[隐私说明](PRIVACY.md)。相关源码包括[自动轮换](Sources/PinRotation.swift)、[照片去重](Sources/PinPool.swift)、[钥匙串存取](Sources/SteamKeychain.swift)和 [Steam 辅助程序](Steam/LiquidMain.cs)。
