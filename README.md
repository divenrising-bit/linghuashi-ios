# 灵画师 iOS 版（云编译 + 自签）

安卓包是「WebView + H5 游戏 + 本地资源更新」，没有原生库依赖，所以 iOS 可以用同一套思路复刻：
**WKWebView + 本地 HTTP 服务（127.0.0.1:39611）+ 同一份加速引擎 + 同一个热更清单**。

你手上没有 Mac，所以路线是：**GitHub Actions 的 macOS 机器编译出未签名 ipa → 你在 Windows 上用 Sideloadly 用自己的 Apple ID 签名 → 装进 iPhone**。

---

## 一、这套工程里有什么

```
灵画师iOS工程/
├─ project.yml                     XcodeGen 工程描述（CI 用它生成 .xcodeproj）
├─ Sources/
│  ├─ AppDelegate.swift            入口
│  ├─ ViewController.swift         WKWebView + 启动图 + 注入引擎 + JS 桥
│  ├─ LocalServer.swift            本地 HTTP 服务（等价安卓 shouldInterceptRequest，支持 Range）
│  └─ Updater.swift                热更（等价 UpdateManager.java：清单 + sha256 + 并发下载）
├─ Resources/
│  ├─ engine.js                    加速引擎（跟安卓版完全同一份）
│  ├─ panel.js                     悬浮球 + 面板（安卓那套原生面板的 DOM 版）
│  └─ LaunchScreen.storyboard      启动图
└─ .github/workflows/build-ios.yml 云编译流水线
```

关键设计：

- **ipa 只有几 MB**，不带 1.18GB 资源。首次启动会自己去 `https://sdk.lhs.lat/game/current.json` 拉清单、逐文件 sha256 校验下载到 App 沙盒，之后每次启动只做增量对比。
- 游戏页面由本地服务提供，Origin 是 `http://127.0.0.1:39611`，跟安卓版一致，登录、区服、WebSocket 都走原逻辑。
- 加速引擎是同一份 `engine.js`：帧内虚拟时钟 + spine/Tween/egret 定时器三处注入，面板上保留「安全模式：只加速动画」开关。

---

## 二、编译：三步

1. 在 GitHub 新建一个仓库（Private 也行），把这个目录里的全部文件推上去（`.github` 目录要一起推）。
2. 进仓库 **Actions → build-ios → Run workflow**，等 5–10 分钟。
3. 构建完成后在运行记录底部下载 `LingHuaShi-unsigned-ipa`，解压得到 `LingHuaShi-unsigned.ipa`。

如果构建报错，把 Actions 里红色的日志段贴给我，我按报错改代码（我这边是 Windows，没法本地编译验证，第一次大概率要修一两处）。

---

## 三、签名装到 iPhone（Windows 上做）

### 方案 A：免费 Apple ID 自签（不花钱，7 天重签）

1. Windows 装 **iTunes**（微软商店版）或 **Apple Devices**，确保电脑能识别 iPhone。
2. 装 **Sideloadly**（sideloadly.io），打开后连手机。
3. 把 `LingHuaShi-unsigned.ipa` 拖进 Sideloadly，Apple ID 填你自己的，点 Start，输入密码（用于生成描述文件）。
4. 手机 **设置 → 通用 → VPN与设备管理** 里信任你的开发者证书。
5. 每 7 天到期后，重复第 3 步覆盖安装一次即可；**同一 Bundle ID 覆盖安装，游戏存档和已下载的资源不会丢**。

### 方案 B：付费开发者账号（$99/年）

证书一年有效，不用频繁重签，Sideloadly / Xcode 都行，流程同上。

### 方案 C：越狱设备 + TrollStore

TrollStore 可以直接装未签名 ipa，永久不掉签，不需要 Apple ID。

---

## 四、装好之后怎么用

1. **第一次启动**：显示「正在检查游戏更新」，走 Wi-Fi，1.18GB 大约十几分钟，进度条会动。中途退出没关系，重进会跳过已下载的文件（按大小 + sha256 校验）。
2. 进游戏后，右上角有个写着「速1x」的小球：
   - 点一下 → 打开面板；
   - 按住拖动 → 换位置（避开技能按钮）。
3. 面板里：
   - 倍率 **1/2/3/5/10/50/100**；
   - **安全模式：只加速动画**（开=只快画面，逻辑 1×；关=全程加速，会涨进度也会被服务器看出来）；
   - **HUD**：左上角显示实时倍率；
   - **重载**：重开页面；**检查更新**：强制重新对比清单；**恢复 1x**。
4. 设置会记在本地，下次启动自动恢复。

---

## 五、必须知道的限制

- **这不是"APK 转 iOS"**，是从零写的 iOS 壳：能进游戏、能加速、能热更，但界面细节（比如安卓那套原生面板的样式）换成了 iOS 版的样子。
- **7 天掉签**：免费账号签名到期后 App 打不开，重签一次就好，存档不丢。
- **账号风险**：iOS 上第一次登录，设备环境和安卓不同，如果这游戏有设备指纹风控，可能触发验证；建议先用小号试一次。
- **未验证项**：我无法在本机编译/装机，Swift 代码是基于同一套逻辑写的，第一次云构建可能需要修编译错误；功能上「本地服务 + 注入引擎」这条路跟安卓完全同构，风险主要在 WKWebView 的细节差异。
- 游戏内的语音/视频、支付这些如果用到原生能力，iOS 版可能不完整（安卓版也没做这些）。

---

## 六、可选：把资源打进包（离线安装，不推荐）

默认是首次启动联网下载。如果你想要一个开箱即用的包：

```powershell
# 在 Windows 上跑，从 APK 抽出 assets/game 到 Resources/game
powershell -ExecutionPolicy Bypass -File .\tools\extract_assets.ps1 -Apk "C:\Users\diven\Desktop\灵画师.apk"
```

抽完 `Resources/game` 会有 1.18GB，仓库放不下（GitHub 单文件 100MB 限制），只能本地 Xcode 构建。所以默认别这么做。

---

## 七、想改的东西

- 包名：`project.yml` 里 `PRODUCT_BUNDLE_IDENTIFIER`
- 显示名：`project.yml` 里 `CFBundleDisplayName`
- 版本号：`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`
- 面板样式：`Resources/panel.js` 顶部的 CSS
- 加速逻辑：`Resources/engine.js`（跟安卓工程里的 `speed/engine.js` 是同一份，改一边记得同步另一边）
