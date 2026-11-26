# MacGPS（Mac位置修改）

纯原生 macOS 地图选点与模拟定位工具（支持 Apple Silicon 与 Intel 双架构），无需终端、Python 或手动编写 GPX。在地图上点击、拖动红针、搜索地点、输入经纬度，或粘贴高德 / Apple / Google 地图分享链接，即可一键写入这台 Mac 的模拟定位配置并随时还原。

## 核心特性

- **可切换多地图提供商 + 自定义瓦片源**：默认使用 **高德地图（街道）**（中国大陆自动与真实 WGS-84 双向纠偏，落点与切图无偏移）；点击右上角切换胶囊或菜单栏「显示 → 地图提供商」，可一键切换 **Apple 地图（标准 / 卫星混合）**、**高德地图（卫星）**、**OpenStreetMap**、**CARTO 现代地图（浅/深色自适应）**、**Google 地图**、**Esri 卫星影像**，或配置任意 **自定义 XYZ / TMS 瓦片 URL**（支持 `{z}/{x}/{y}`、`{-y}`、子域 `{s}` 与 `WGS-84` / `GCJ-02` 坐标系）。
- **多源地点搜索 + 分享链接解析**：地点搜索支持在 **Apple 地图** 与 **OpenStreetMap (Nominatim)** 之间自由切换；搜索框支持直接粘贴高德地图（含 `surl.amap.com` 短链接及整段分享文案）、Apple 地图或 Google 地图分享链接，高德中国大陆坐标自动纠偏为 WGS-84。
- **macOS 原生 Liquid Glass 界面**：在 macOS 26 及以上启用原生 `NSGlassEffectView`、`NSGlassEffectContainerView` 与玻璃胶囊控件；在 macOS 13–15 上自动回退为原生 `NSVisualEffectView` 毛玻璃，同时原生支持 Intel（`x86_64`）与 Apple Silicon（`arm64`）。
- **常用收藏与地图图钉**：一键收藏常去地点并以快捷胶囊常驻面板顶部；支持重命名、在地图上打上独立图钉标记并点击图钉快速切点。
- **独立校验提权与事务回滚**：GUI 以普通用户运行；管理员写入由 SHA-256 与代码签名双重校验的独立组件 `MacLocationHelper` 执行，首次操作自动备份原始设置，连续换点始终保留首次原始备份并支持失败回滚。
- **一键常规重启**：应用或恢复写入成功后，通过 `com.apple.loginwindow` 发起常规系统重启（不强制终止其他应用，提醒先保存工作）。

## 安装与使用

前往 [Releases](https://github.com/chuupiAye/macgps/releases) 下载 `Mac位置修改-1.3.zip`，解压后将 `Mac位置修改.app` 拖入「应用程序」即可使用（最低要求 **macOS 13.0 Ventura**，原生支持 Intel 与 Apple Silicon）。

> 本版使用临时签名，未经 Apple 公证。首次打开若提示无法验证开发者：先尝试打开一次，再到「系统设置 → 隐私与安全性 → 安全性」中找到本应用，点击「仍要打开」并确认。

1. 在地图上点选、拖动红色标记、搜索地名、输入坐标，或粘贴高德 / Apple / Google 分享链接；右上角可随时切换地图提供商与搜索服务。
2. 点击「应用位置」，核对确认框中的 WGS-84 坐标并通过管理员授权。看到「配置已写入」后保存工作，点击「立即重启 Mac」或手动重启。
3. 重启后可在苹果「地图」核对当前位置。卸载前请先点「恢复定位」并重启以还原原始设置。

常用快捷键：`⌘F` 搜索或粘贴链接，`⌘0` 回到选定位置，`⌘+` / `⌘-` 缩放，`⌘Q` 退出。

## 权限、备份与隐私

- 原始备份保存在 `/var/db/mac-location-preferences-probe/`（root 持有 `0700`，文件 `0600`），连续换点始终保留首次原始备份 `original.json`，中断记录保存在 `pending.json`。请勿手动删除或编辑。
- App 不主动读取你的真实位置（`showsUserLocation = false`）；第三方地图瓦片仅使用无 Cookie 的内存缓存，搜索结果缓存仅存内存；展开「位置记录」可一键清除全部本机记录、收藏、图钉与缓存（不影响系统备份）。

## 从源码构建与测试

在装有 Xcode Command Line Tools 的 Mac 上，从仓库根目录执行：

```sh
./build.sh
```

构建脚本会自动运行 **33 项测试**（18 项定位事务与回滚测试 + 13 项 UI/地图源/坐标纠偏/链接解析/收藏测试 + 2 项提权组件完整性校验），并生成 `arm64 + x86_64` 通用 `.app`。

打包发布压缩包与 SHA-256 校验文件：

```sh
./Tools/package.sh ../dist
```

## 联系作者

如遇到问题、有功能建议或想交流使用，欢迎微信扫码联系作者，或直接提交 [Issue](https://github.com/chuupiAye/macgps/issues)：

<img src="AuthorQR.png" alt="联系作者二维码" width="180" />

---

## 致谢与开源许可

本项目的底层 macOS 模拟定位配置项及备份格式基于开源项目 [FOJGF/macos-simulated-location](https://github.com/FOJGF/macos-simulated-location)（MIT License），在此向原作者致谢。

在此基础上，**MacGPS** 重写为纯原生 macOS 图形化应用，并新增了多地图提供商切换与自定义瓦片源、分享链接解析与 GCJ-02 双向纠偏、常用收藏与地图图钉、双架构通用打包、独立校验提权组件及一键常规重启等功能。

本项目同样采用 **MIT License** 开源，详见 [LICENSE](LICENSE) 与 [ORIGINAL-LICENSE](ORIGINAL-LICENSE)。
