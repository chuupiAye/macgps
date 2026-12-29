# Changelog

本文件按时间倒序记录 **MacGPS（Mac 位置修改）** 的功能迭代、安全加固、Bug 修复与验证结果。

## 2026-12-29 — 统一升级苹果味品牌 Logo（`yushu-apple-logo` 规范）

- **更新内容**：将 MacGPS 应用图标升级为 Apple Maps Tahoe 通透叠层液态玻璃定位导航标（`AppIcon.icns` 与 `Tools/AppIcon-1024.png`），统一对标工作室三大苹果风标杆。
- **修改内容**：更新 `AppIcon.icns`, `Tools/AppIcon-1024.png`。
- **原因与踩坑**：对齐宇数工作室三大旗舰标杆（浅图通透叠层玻璃、Mac解锁助手欧泊微光、投音深邃黑曜石极简），并按平台原生规格分别输出 macOS HIG `.icns`、iOS 1024 无透明 RGB、Android Adaptive Icon 与 Web Retina Favicon。
- **验证方式**：校验所有输出尺寸/色彩通道、`sips` 验证 `.icns`、`bash -n` 校验构建脚本、XML 解析校验 Android 图标清单并通过 156px/24px 双背景目视验收。

## [2026-12-25] 安全审计、核心 Bug 修复、Magpie 风格自动更新与全离线测试补齐

### 更新内容
- **新增 Magpie 风格自动更新引擎（`AutoUpdater.swift`）与 POSIX 一键安装/原地升级脚本（`install.sh`）**：
  - 支持直连 GitHub、`https://ghfast.top/` 及自定义 HTTPS 镜像前缀，内置防注入镜像校验（拦截空格、控制字符、Shell 元字符、明文 `http://`、内嵌账密、`localhost`/`127.*`/`169.254.*` 与 GitHub 官方域名误填，自动剥离误粘贴的 `https://github.com/...` / `raw.githubusercontent.com/...` 后缀）。
  - 实现 3 路容错 `releases/latest` 探测（直连 GitHub API → 镜像/直连 `releases/latest` 重定向与 HTML 探测 → 镜像失败时降级直连 API 并自动包裹镜像下载地址）。
  - 实现严格 SemVer 2.0.0 版本比较（兼容 `1.3` 与 `v1.3.0`、预发布标识比较、忽略 `+build` 元数据）与 6 小时冷却静默检查（手动检查可穿透冷却）。
  - 在应用菜单新增「检查更新…」，并在「关于 MacGPS」面板集成检查更新、镜像源配置、打开下载与复制一键升级命令入口。
  - 新增严格 POSIX `install.sh`（默认仓库 `chuupiAye/macgps`），支持 `--mirror` / `--proxy` / `--version` / `--dest` / `--uninstall`，安装前校验 `CFBundleIdentifier` 与 `codesign --verify --deep --strict --all-architectures`，原子替换且绝不删除 `/var/db/mac-location-preferences-probe/` 恢复备份。
- **扩展分享链接解析支持 OpenStreetMap 与多区域 Google / Apple 地图链接**。
- **全离线单元测试扩充至 52 项**（`LocationCore` 21 项、`UILogic` 17 项、`AutoUpdater` 7 项、`HelperIntegrity` 7 项），覆盖核心事务、坐标系纠偏、分享链接、自定义瓦片安全、特权参数防注入与自动更新，全程零 `sudo`、零网络、零 GUI 启动。

### 修改内容与修复的真实 Bug / 安全隐患
1. **修复 GCJ-02 ⇄ WGS-84 边界震荡 Bug（`UILogic.swift`）**：
   - **原因与踩坑**：`ChinaCoordinateTransform.gcj02ToWgs84` 在迭代求解内部调用了带边界框裁剪的 `wgs84ToGcj02`，导致紧邻香港/澳门/国界线的大陆坐标（如 `(22.40, 114.452)`、`(22.15, 113.602)`、`(39.0, 73.502)`）在第 1 轮迭代越界后偏移归零并在偶数次迭代后回弹至未纠偏原值，产生约 500 米定位误差。
   - **修复**：迭代内直接计算连续偏移函数 `delta(lat:lon:)`，并对 `NaN`/`Infinity` 及极值边界增加防越界保护。
2. **修复自定义瓦片 URL 明文 HTTP 与注入 / SSRF 风险（`UILogic.swift`、`GlassComponents.swift`）**：
   - **原因与踩坑**：此前 `CustomMapProviderConfig.validated` 与 `ProviderTileOverlay.loadTile` 允许明文 `http://`，且未校验 `{s}` 子域字符集（如 `evil.com#`、`a@evil.com` 可劫持域名）、未拦截内嵌账密及 `localhost`/`127.*`/`169.254.*`/`[::1]` 回环与云元数据地址；同时 `TileOverlaySpec.resolvedURL` 中 `abs(x + y)` 存在整型溢出崩溃隐患。
   - **修复**：在配置校验与网络请求双层强制拦截非 `https://`，严格限制子域为 DNS 标签字符 `[A-Za-z0-9-]` 并校验全部子域展开结果，拦截账密/控制字符/回环与链路本地地址，修复 `resolvedURL` 坐标边界与无溢出取模。
3. **修复高德短链接 HTML 截断导致多字节 UTF-8 解析返回 `nil` 的 Bug（`main.swift`）**：
   - **原因与踩坑**：`resolveAmapShortLink` 使用 `String(data: d.prefix(250_000), encoding: .utf8)`，当网页超过 250 KB 且字节切点落在中文多字节字符中间时，整个 HTML 会被解码为 `nil` 导致坐标提取失效。
   - **修复**：改用 `String(decoding: d.prefix(250_000), as: UTF8.self)`。
4. **修复分享链接解析正则与域名校验漏洞（`UILogic.swift`）**：
   - **原因与踩坑**：`urlRegex` 将 ASCII `)` 写入排除集导致 `q=loc:lat,lon(Label)` 被截断；`htmlLatLonRegex` 中 `"lo?ng?"` 误匹配短键名 `"l"` 且不匹配整数坐标；`isAllowedAmapHost` 未拦截 `.amap.com`/`..amap.com` 畸形主机；Google 地图缺少区域域名、`query=`/`daddr=`/`/place/<Name>/` 提取且不支持 OpenStreetMap 链接；高德 `p=`/`q=` 含逗号地名被截断。
   - **修复**：修正 `urlRegex` 并改用括号平衡剥离尾部包裹符号；收紧 `isAllowedAmapHost` / `isAllowedGoogleMapsHost`（拒绝 `google.com.evil.com` 仿冒）；修正 JSON 经度正则为 `(?:lon|lng|longitude)`；新增 OpenStreetMap 链接解析并完善 Google / Apple / 高德参数覆盖。
5. **加固特权提权脚本与临时文件边界（`PrivilegedAction.swift`、`LocationCore.swift`）**：
   - **原因与踩坑**：`PrivilegedAction.run` 此前使用默认权限写入临时 helper 文件且 `stageAndRun` 未在进入 `$((length + 1))` 前校验 `$length`/`$hash`/`$parent` 及符号链接来源，退出 `trap` 未保留原退出码；`DiskBackups` 存在 `Darwin.read`/`write` 未循环处理短读写与 `EINTR` 及缺少文件名遍历防护；`LocationCore.validate` 未校验 `float`/`integer`/`boolean` 数值合法性，`equivalent` 在 macOS `defaults -float` 32 位浮点 7 位有效数字舍入时可能误判核验失败。
   - **修复**：新增 POSIX `O_CREAT|O_EXCL|O_NOFOLLOW` `0600` 临时文件写入、`stageAndRun` 全参数与非符号链接硬校验、`--` 选项终止符与保退出码 `trap`，抽取可离线单测的参数校验与单引号转义函数；修复 `DiskBackups` 循环读写与文件名校验，完善 `validate` / `equivalent` 数值与浮点容差检查，规范化 `-0.0`。
6. **修复 UI 状态、内存泄漏与边界异常（`GlassComponents.swift`、`main.swift`、`UILogic.swift`）**：
   - **修复**：`ProviderTileOverlay` 跟踪并支持 `invalidate()` 取消切换底图后的在途瓦片任务，避免旧图层回调误触发离线提示且消除 `Sendable` 闭包并发警告；`applicationWillTerminate` 清理定时器、搜索/链接任务并调用 `invalidateAndCancel()` 打破 `linkSession` 代理强引用环；修复 `showToast` 连续弹出时旧动画回调提前隐藏新提示的竞态；修复 `centerMap` 在极点纬度 `±90°` 生成非法 `MKMapRect`；修复 `Bool` 桥接 `NSNumber` 误解码坐标、`-0.0000001` 名称丢失、Nominatim 畸形/空 `display_name` 边界及 Apple Maps 无结果误报网络错误；消除 `main.swift` 中多处强制解包并修复禁用按钮残留 hover 态。

### 验证方式
- 全量通用架构编译（`arm64 + x86_64`，Swift 5 模式，输出至临时目录，零错误零警告）：`MACLOCATION_BUILD_DIR=<tmp>/build bash build.sh <tmp>/Mac位置修改.app` + `codesign --verify --deep --strict --all-architectures` 通过。
- 全量 52 项离线单元测试 100% 通过：`LocationCore` 21/21、`UILogic` 17/17、`AutoUpdater` 7/7、`HelperIntegrity` 7/7。
- Shell 语法与参数边界校验：`sh -n install.sh`、`bash -n build.sh` 及 `normalize_mirror` / 非法参数拦截验证通过。
