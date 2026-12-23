<p align="center">
  <img src="docs/images/icon.png" width="120" height="120" alt="Folio 应用图标" />
</p>

<h1 align="center">Folio</h1>

<p align="center">
  <strong>让每一扇窗口，都有触感。</strong><br/>
  100% 纯本地离线、120 Hz Metal 驱动的 macOS 窗口动效工作室 —— 内置 40 款精调 GPU 着色器、零联网、内置着色器工作室。
</p>

<p align="center">
  <a href="https://github.com/lw1912190101/folio/releases/latest"><strong>下载最新版安装包（.dmg / .zip）</strong></a> ·
  <a href="README.md">English</a> ·
  <a href="docs/EFFECTS.zh-CN.md">编写自定义特效</a>
</p>

---

<p align="center">
  <img src="docs/images/overview-dark.png" width="820" alt="Folio 工作室总览（深色模式）" />
</p>

<p align="center">
  <img src="docs/images/effects-dark.png" width="405" alt="Folio 特效库（深色模式）" />
  <img src="docs/images/effects-light.png" width="405" alt="Folio 特效库（浅色模式）" />
</p>

## 核心特性

- **40 个内置精调 Metal 特效**（全部通过 Retina 2560×1600 下的 8 ms/帧 GPU 性能校验）：
  - **29 个退场特效（关闭 / 退出 / 最小化）**：琴键滑落、樱花吹雪、布边抽纬、书页落下、干刻、铅垂、镶拼、百叶窗、水墨晕散、光圈闭合、书脊翻页、棱镜色散、瓷砖翻转、沙漏堆沙、折纸折叠、燃烧、水波消散、跃迁拉伸、老电视、像素消散、字符矩阵、故障、黑洞、灰飞烟灭、玻璃碎裂、贴纸撕下、彩纸礼花、融化、吸入光标。
  - **11 个登场特效（打开窗口，零采样 0 ms 直通）**：流萤初升、描金、套准、取景对焦、晨露初霁、晨光开幕、光晕绽放、霓虹扫描、涟漪登场、流光、星光。
- **零空窗无缝交接**：在放行 `⌘Q` / `⌘W` / 红灯关闭按钮前，通过 `CATransaction` 原子预置 Display P3 原生色域首帧，配合 8 ms 零阻塞离屏追踪，彻底告别关窗先露桌面再回弹；完整支持微信、Telegram、邮件、音乐、Electron 等隐藏式关闭应用。
- **现代 Studio 视觉界面**：4 栏式 macOS 工作台（总览 / 特效库 / 规则与场景 / 权限与诊断），松针青 × 珊瑚朱 × 暖象牙品牌视觉，配备 2×2 实时渲染场景卡、一键风格预设（纸韵手作 / 赛博霓虹 / 灵动趣味 / 全特效随机）与深浅双色外观适配。
- **内置 Metal 着色器工作室**：支持拖放导入/导出 `.metal`、代码编辑器（防误丢未保存确认、带 `prelude` 速查抽屉）、实时编译报错、一键校验与 GPU 帧耗时测速（`⌘S` 保存编译、`⌘R` 立即试播）。
- **完善的系统与场景规则**：
  - 全局一键开关快捷键（`⌃⌥⌘F`，兼容 Caps Lock 与多键盘布局）+ 底部毛玻璃轻提示 HUD
  - 临时暂停（30 分钟 / 1 小时 / 3 小时）与开机自启动
  - 按 App 定制专属特效、拖拽 `.app` 加入排除列表
  - 智能条件：遵循系统「减弱动态效果」、跳过全屏窗口、低电量模式自动暂停、最小窗口尺寸过滤
  - 多核并行着色器编译、实时窗口活动日志、Metal 显卡与显存缓存监控、全着色器一键测速，以及 JSON 配置导出/导入
- **本地优先与隐私纯净**：无 AI、无在线市场、无账号登录、无后台联网；窗口截图仅暂存内存并自动限额清理，仅在你手动点击「检查更新」时访问 GitHub Releases 获取新版本。

### 精选特效逐帧预览

<p align="center">
  <img src="docs/images/showcase-closing.png" width="820" alt="退场特效联系表" />
</p>

<p align="center">
  <img src="docs/images/showcase-opening.png" width="820" alt="登场特效联系表" />
</p>

## 安装使用

### 直接下载成品安装包

1. 前往 [GitHub Releases](https://github.com/lw1912190101/folio/releases/latest) 下载 **`Folio-*-macOS-universal.dmg`**（或 `.zip`）。
2. 将 **`Folio.app`** 拖入 **`/Applications`**（应用程序）。
3. 首次启动若遇到 macOS 未知开发者提示，执行以下命令清除隔离属性后打开：
   ```sh
   xattr -cr /Applications/Folio.app
   open /Applications/Folio.app
   ```

### 从源码编译

需要 macOS 14 或更高版本，以及 Swift 6 / Xcode Command Line Tools。

```sh
git clone https://github.com/lw1912190101/folio.git && cd folio
scripts/build-app.sh
open build/Folio.app
```

原地更新 `/Applications/Folio.app`（使用固定本地证书签名时可自动保留系统权限）：

```sh
scripts/update-app.sh
```

打包可分发的 `.dmg`、`.zip` 与 `SHA256SUMS.txt`：

```sh
scripts/package-release.sh
```

## 权限说明

| 权限 | 用途 |
| --- | --- |
| **辅助功能**（必需） | 感知窗口打开、关闭、最小化；在 `⌘W` / `⌘Q` / `⌘M` 和点击关闭按钮时短暂停留拍下最后一帧并预置无缝首帧。 |
| **屏幕录制**（可选） | 获取 Display P3 真实窗口画面。未开启时自动回退为带 App 图标的磨砂卡片。 |

## 编写自定义特效

每个特效都是 `~/Library/Application Support/Folio/Effects/` 下的单个 `.metal` 文件（也可以直接拖入「特效库」导入），保存即热重载。详细规范见 [docs/EFFECTS.zh-CN.md](docs/EFFECTS.zh-CN.md)。旧版 `Exit/Effects` 下的自定义文件会在首次启动时自动迁移，着色器接口 `constant Exit& u` 保持 100% 兼容。

命令行开发者工具：

```sh
build/Folio.app/Contents/MacOS/Folio --check                     # 多核并行编译全部着色器
build/Folio.app/Contents/MacOS/Folio --validate                  # 校验首尾帧与 GPU 帧耗时预算
build/Folio.app/Contents/MacOS/Folio --bench                     # Retina 分辨率 GPU 性能基准测试
build/Folio.app/Contents/MacOS/Folio --render-sheet out.png      # 渲染逐帧联系表 PNG
```

## 开源许可

MIT License — 详见 [LICENSE](LICENSE)。
