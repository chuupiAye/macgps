<div align="center">

# MacGPS（Mac 位置修改）

**在 Mac 上点一下地图，就能修改这台电脑的定位。**

无需命令行、无需配置环境，打开即用，用完随时一键还原。  
支持 Apple Silicon（M 系列）与 Intel 芯片 · 需 macOS 13 及以上

[⬇️ 下载最新版本](https://github.com/chuupiAye/macgps/releases) · [💬 联系作者](#联系作者) · [🛠 从源码构建](#开发者说明)

</div>

> [!IMPORTANT]
> **首次打开时，需要在「设置 → 隐私与安全性」中，点击「允许」**（部分系统显示为「仍要打开」）。  
> 本软件免费开源、未使用付费苹果开发者签名，首次打开被系统拦截属于正常现象，放行一次即可正常使用。

---

## 能做什么？

- **选点很顺手**：点击地图、拖动红色图钉、搜索地名、输入经纬度，或者直接把高德 / 苹果 / Google / OpenStreetMap 地图的分享链接粘到搜索框里都能直接定位。
- **地图随时换**：默认高德地图，右上角一键切换苹果地图、卫星图、OpenStreetMap、CARTO、Google 地图，也支持自己填地图源。
- **常去地点一键切**：点星标就能收藏常用位置，常驻在面板顶部，还能在地图上打图钉标记。
- **改完随时能恢复**：首次修改前会自动备份原始定位，不想用了点「恢复定位」重启就能还原，卸载软件前记得先点恢复。
- **原生好看又省心**：贴合 macOS 原生风格（macOS 26 自动启用 Liquid Glass 玻璃质感），不读取你的真实位置，支持一键常规重启。

---

## 怎么用？

1. **方式 A（推荐，一行命令安装 / 原地升级）**：
   ```sh
   # 直连 GitHub
   curl -fsSL 'https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh

   # 国内加速镜像（ghfast.top）
   curl -fsSL 'https://ghfast.top/https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh -s -- --mirror 'https://ghfast.top/'
   ```
   **方式 B（手动下载）**：前往 [Releases 页面](https://github.com/chuupiAye/macgps/releases) 下载最新压缩包，解压后把 **Mac位置修改.app** 拖进「应用程序」。
2. 双击打开（如被拦截，前往 **设置 → 隐私与安全性 → 点击「允许」**）。
3. 在地图上选好想去的地点，点击 **「应用位置」** 并输入开机密码授权。
4. 保存手头工作后，点击 **「立即重启 Mac」**，重启后打开苹果「地图」就能看到定位已经生效。

> 用完想恢复真实定位？打开软件点 **「恢复定位」** 并重启即可。软件内置静默检查更新（每 6 小时最多一次），也可在菜单栏「检查更新…」或「关于 MacGPS」中配置国内镜像一键升级。

---

## 联系作者

遇到问题、有想法建议，或想交流使用，欢迎微信扫码联系作者，也可以直接提 [Issue](https://github.com/chuupiAye/macgps/issues)：

<img src="AuthorQR.png" alt="联系作者二维码" width="180" />

---

## 开发者说明

<details>
<summary>点击展开：常用快捷键、隐私与备份机制、从源码构建</summary>

### 常用快捷键
- `⌘F`：搜索地点或粘贴分享链接
- `⌘0`：回到当前选定位置
- `⌘+` / `⌘-`：放大 / 缩小地图
- `⌘Q`：退出应用

### 隐私与备份说明
- 本软件不读取你的真实位置，地图瓦片与搜索结果仅使用无 Cookie 的内存缓存；展开「位置记录」可一键清除全部本机记录、收藏与缓存。
- 首次修改定位时会自动备份原始系统配置到 `/var/db/mac-location-preferences-probe/`，后续多次换点都会保留这份初始备份，切勿手动删除。
- 界面以普通权限运行，管理员写入由内置完整性校验后的独立组件 `MacLocationHelper` 执行。
- 高德中国大陆坐标与自定义 GCJ-02 地图源均会自动与标准 WGS-84 坐标双向纠偏。

### 从源码构建与测试
需要 macOS 与 Xcode Command Line Tools，在仓库根目录执行：

```sh
bash build.sh
```

构建会自动运行 52 项全离线单元测试（核心备份与回滚事务、UI/坐标/纠偏/分享链接/自定义瓦片安全、Magpie 风格自动更新与镜像防注入、提权参数转义与组件完整性校验），并生成 `arm64 + x86_64` 双架构通用应用。

打包分发压缩包与 SHA-256 校验文件：

```sh
bash Tools/package.sh ../dist
```

</details>

---

## 致谢与开源协议

本项目的底层 macOS 模拟定位配置与备份格式基于开源项目 [FOJGF/macos-simulated-location](https://github.com/FOJGF/macos-simulated-location)（MIT License），在此向原作者致谢。

在此基础上，**MacGPS** 重写为纯原生 macOS 图形应用，并新增了多地图提供商切换与自定义瓦片源、分享链接解析与自动纠偏、常用收藏与地图图钉、双架构打包及一键重启等功能。

本项目基于 **MIT License** 开源，详见 [LICENSE](LICENSE) 与 [ORIGINAL-LICENSE](ORIGINAL-LICENSE)。
