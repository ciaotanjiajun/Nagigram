# Nagigram

**Nagigram** 是一个用 **Rust 核心 + Flutter 界面** 从零实现的第三方 Telegram 客户端，支持 **Windows / Android / Linux** 三端。
参考 Turrit 的功能方向，协议和本地数据库由 **TDLib 1.8.72** 负责，Rust 负责进程内调度、配置、广告过滤与窗口，Flutter 只做界面层，二者通过 FFI 通信；全部核心代码零第三方 crate / 零第三方 Dart 包。

> 非官方客户端，与 Telegram 官方无关联，不冒充官方；不内置 `api_id / api_hash`，请使用自己在 [my.telegram.org](https://my.telegram.org) 申请的凭据，凭据只保存在本机。

当前版本：**2026.12.24.4**（日期制 CalVer：`日期` 为正式版，`日期.当天第N版` 为测试版）

---

## 功能

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 登录（api 凭据 → 手机号 → 验证码 → 两步验证） | 已实现 | 真实 TDLib 流程 |
| **扫码登录** | 已实现 | 自研 QR 编码器（`lib/core/qr_code.dart` + `lib/ui/qr_view.dart`，零第三方包），TDLib `requestQrCodeAuthentication` 生成登录二维码，手机 Telegram 扫码确认即登录；登录页可在手机号 / 扫码之间切换 |
| 会话列表与聊天 | 已实现 | 搜索、筛选（全部/未读/私聊/群组/频道）、未读数、时间格式化、消息气泡、发送文本 |
| 图片消息 | 已实现 | `messagePhoto` 解析最佳尺寸，TDLib `downloadFile` 下载后渲染，支持说明文字与翻译 |
| 文件消息 | 已实现 | 文件卡片（图标、名称、大小），下载后用系统默认程序打开 |
| 语音 / 视频 / 贴纸消息 | 已实现 | 语音条、视频卡片、贴纸展示；下载后用系统播放器打开 |
| 消息翻译 | 已实现 | 逐条「翻译」+ 可选自动翻译；Google `clients5` 默认，失败回退 `translate.googleapis`，可填自建地址；9 种目标语言 |
| 广告过滤 | 已实现 | Rust 侧关键词匹配（不区分大小写），命中折叠隐藏，可在设置页编辑规则 |
| 隐私检测 | 已实现 | 读取 5 项隐私设置并评分，可一键改为 所有人 / 联系人 / 不允许 |
| 频道 Timeline | 已实现 | 聚合已加入频道最近帖子，图片预览、翻译、加载更多分页、跳转频道 |
| 多账号 | 已实现 | 左下角头像切换账号、添加/移除账号；每个账号独立 TDLib client 与 `accounts/<key>/` 数据目录 |
| 主题 | 已实现 | 跟随系统 / 浅色 / 深色（Material 3 动态取色） |
| **免代理直连（内置 MTProxy）** | 已实现 | 仿 Pexiov「免代理直连」思路：无需自备代理，自动拉取公开 MTProxy 节点（FakeTLS 优先），逐个调用 TDLib `testProxy` 实测到 Telegram 数据中心的连通性与延迟，选最快线路后 `addProxy` / `enableProxy` 应用到账号，关闭时 `disableProxy` 恢复直连；支持自定义 `tg://proxy?...` / `host:port:secret` 节点与三步自检结果展示 |
| 短视频 / 网盘 | 占位页 | 明确标注「下一阶段」 |
| 响应式布局 | 已实现 | 桌面（Windows/Linux）左侧 NavigationRail 两栏（会话列表 + 聊天）；手机（Android）底部 NavigationBar 单栏，列表 ⇄ 聊天页带返回键与系统返回手势 |

### 免代理直连说明

Pexiov 的「免代理直连」用的是 Android 17 平台 ECH（TLS 加密 SNI）直连 Cloudflare 前置的域名；Telegram 的 MTProto 不是 TLS/HTTPS，不能照搬 ECH。Nagigram 采用 Telegram 生态里的等价做法：**内置公开、自动更新的 MTProxy 节点列表 + TDLib 原生连通性实测 + 自动选最快线路**。

- 节点来源：`0xRadikal/Free-Telegram-Proxy`（`top100.txt`、`faketls/tg.txt`）与 `SoliSpirit/mtproto`（`verified.txt`）
- 测速：TDLib `testProxy`（`proxyTypeMtproto`，dc_id=2），每批 4 个并发，最多测 16 个候选，凑够 2 个可用即停并选最快
- 应用：`getProxies` 复用已有节点 → `enableProxy`，否则 `addProxy(enable: true)`；关闭时 `disableProxy`
- 持久化：`direct_proxy_enabled`、`direct_proxy_manual`、`direct_proxy_best`、`direct_proxy_best_ms`、`direct_proxy_tested_at`（写入 `config.kv`）
- 说明：公共节点由第三方维护，仅做流量转发，不保证长期稳定与隐私安全；可随时填写自己的 MTProxy 替换

---

## 下载与产物

仓库 Release 提供三端构建产物（文件名首字母大写、显式标注架构）：

| 平台 | 产物 |
| --- | --- |
| Windows x64 | `Nagigram-Setup-<version>-x64.exe`（安装包，含桌面快捷方式与静默升级卸载，推荐）；`Nagigram-Windows-<version>-x64.zip`（便携包，解压后运行 `Nagigram.exe`） |
| Android arm64 | `Nagigram-Android-<version>-arm64.apk` |
| Linux amd64 | `Nagigram-Linux-<version>-amd64.deb`、`Nagigram-Linux-Portable-<version>-amd64.tar.gz` |

Android 正式签名使用软件通用 release 证书（`CN=Rinagi`，SHA-256 指纹 `93:7E:7B:A4:A4:61:60:E4:E6:1C:62:91:F9:6C:D3:F4:B6:28:BE:7A:30:5A:37:44:89:6B:21:77:3C:57:80:50`，与 Music 同一张证书），密钥不入库。

---

## 构建

### 依赖

- Flutter 3.50.x（stable）
- Rust 1.100.x
- **TDLib 1.8.72**（三端同一版本，二进制不入库，需按平台放到对应位置）：
  - Windows：`third_party/tdlib/windows-x64/tdjson.dll` 及依赖 dll，运行时与 `Nagigram.exe` 同目录
  - Linux：`third_party/tdlib/linux-x64/libtdjson.so`（PyPI `tdjson==1.8.72` manylinux wheel 内 `tdjson.libs/libtdjson-*.so.1.8.72`），运行时放 `lib/libtdjson.so`
  - Android：`android/app/src/main/jniLibs/arm64-v8a/libtdjson.so`（`FaiBah/TDLibAndroidPrebuilt` `v1.8.72-ba53e6a-JSON` 的 `tdjson-JSON-arm64-v8a.zip`）

### Windows

```powershell
cargo build --release --offline --target x86_64-pc-windows-gnu   # 在 src\rust 下，RUSTFLAGS="-C link-self-contained=yes"
flutter build windows --release
```

Rust 产物 `telegram_core.dll` 与 `tdjson.dll` 放在 `Nagigram.exe` 同目录。

### Android（arm64）

```bash
# 先交叉编译 Rust 核心
cargo build --release --target aarch64-linux-android   # 输出 libtelegram_core.so → android/app/src/main/jniLibs/arm64-v8a/
cd android && cp key.properties.example key.properties # 填 keystore 路径与口令
cd .. && flutter build apk --release --target-platform android-arm64
```

`android/app/build.gradle.kts` 强制 release 签名：缺少 `android/key.properties` 或 keystore 文件不存在时构建直接报错。

### Linux（amd64）

```bash
cargo build --release --target x86_64-unknown-linux-gnu
flutter build linux --release
# 把 libtelegram_core.so 与 libtdjson.so 复制到 build/linux/x64/release/bundle/lib/
```

Deb 打包脚本见 `tool/package_deb.sh`（`dpkg-deb` 生成 `/opt/nagigram` + `/usr/bin/nagigram` + hicolor/pixmaps 图标 + `.desktop`，并校验图标主色 `#EADDFF` / `#625B71`）。

---

## 品牌与图标

与 Music 一致的 **Material 3 Monet 双色扁平**风格：`#EADDFF` 浅紫圆角方形底 + `#625B71` 纸飞机（`Icons.send_rounded` 轮廓程序化绘制），不使用渐变或油画风。
图标源 `assets/app_icon.png`（1024×1024）；Windows `.ico`、Android mipmap 自适应图标（含 values-v31 动态取色 `system_*`）与 Linux hicolor 各尺寸图标均由同一母版生成。

---

## 目录结构

```
src/
├─ lib/
│  ├─ main.dart                入口
│  ├─ core/
│  │  ├─ rust_core.dart        Rust FFI 加载（Windows dll / Linux so / Android）
│  │  ├─ td_account.dart       单账号 TDLib 状态机
│  │  ├─ app_state.dart        应用级状态、多账号、配置
│  │  ├─ direct_proxy.dart     免代理直连（MTProxy 获取 / testProxy 测速 / addProxy 应用）
│  │  ├─ translator.dart       翻译
│  │  ├─ qr_code.dart / models.dart / app_version.dart
│  ├─ ui/
│  │  ├─ login_page.dart       登录（手机号 / 扫码）
│  │  ├─ home_page.dart        桌面 NavigationRail / 手机 NavigationBar 响应式外壳
│  │  ├─ chats_page.dart       会话列表（桌面两栏 / 手机单栏）
│  │  ├─ chat_view.dart        会话详情
│  │  ├─ timeline_page.dart    频道 Timeline
│  │  ├─ settings_page.dart    设置（含免代理直连自检）
│  │  ├─ privacy_page.dart / account_switcher.dart / theme.dart / qr_view.dart / widgets.dart
├─ rust/                       telegram_core crate（Cargo.toml + src/lib.rs）
├─ android/                    Android 工程（Kotlin MainActivity + MethodChannel nagigram/platform）
├─ linux/                      Linux 工程（CMake + GTK runner）
├─ windows/                    Windows 工程
├─ assets/                     app_icon.png 与演示素材
├─ test/                       Dart 单元测试
└─ tool/                       FFI 自检与辅助脚本
```

---

## 设计说明

- **非官方**：不内置、不硬编码任何 Telegram 官方 `api_id/api_hash`；首次启动在登录页自行填写。
- **Rust 核心**：`telegram_core` 零第三方 crate，负责加载 `tdjson`、账号 client 生命周期、事件轮询、`config.kv` 配置、广告词匹配、窗口标题（仅 Windows）。通过 `#[cfg]` 区分 Windows / Unix，macOS 未适配。
- **隐私**：翻译会把你点击翻译的消息文本发送到所配置的翻译服务；广告过滤与隐私检测均在本机完成。
- **演示模式**：`NAGIGRAM_DEMO=1` 使用内置示例数据浏览完整界面（含免代理真实测速）；`NAGIGRAM_DEMO=qr` 停在扫码登录页预览。
- **发版规则**：每次修复版本先发布为 GitHub Pre-release（测试版），正式版由每日定时任务将最后一个预发布转换而成。