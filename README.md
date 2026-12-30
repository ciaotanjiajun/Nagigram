# Nagigram

**跨平台第三方 Telegram 客户端「Nagigram」**：支持 **Windows、Android 与 Linux 三端** | **直连 Telegram 服务器**、**扫码登录**、消息翻译、广告过滤、隐私检测、多账号与频道 Timeline。

基于 **Flutter**「Dart 负责界面与业务逻辑」与 **Rust**「进程内调度、配置、广告过滤与窗口集成」构建，两者以 FFI 直连；Telegram 协议由自研 **Rust MTProto 2.0** 协议层负责，三端同构；

自研协议层支持普通会话与 **MTProto 2.0 端到端加密私密聊天**「文本消息、图片与文件媒体、DH 密钥交换与密钥轮换、AES-256-IGE 消息与文件加解密、序号与重传、会话密钥与媒体索引本地持久化」。界面采用 **Material 3** 设计语言与**莫奈取色**；宿主核心零第三方 Rust crate、界面层零第三方 Dart 包。支持 **Windows、Android「arm64」与 Linux「amd64」**，手机与桌面共用同一套业务与界面代码。

> [!IMPORTANT]
> ### 免责与使用声明
>
> 1. **非官方客户端**：本项目是独立开发的第三方 Telegram 客户端，与 Telegram 官方及 Turrit 均无隶属、合作或授权关系，不冒充官方客户端。
> 2. **内置应用身份（临时过渡）**：Telegram 协议要求所有客户端携带 `api_id / api_hash`。本项目已在安装包中内置一组 TDLib 官方示例凭据「`94575 / a3406de8d171bb422bb6ddf3bbd800e2`」，因此安装后可直接扫码登录，不需要用户申请或填写。示例凭据受 Telegram 服务端限流，不适合长期面向大量用户；后续取得自有开发者凭据后，只需替换 `lib/core/builtin_api.dart` 中的两个常量并重新发版。
> 3. **内容与商标**：消息、媒体与商标版权归各自权利人所有；使用本客户端即表示你自行遵守 Telegram 服务条款与所在地法律法规。

## 目录

- [Nagigram](#nagigram)
  - [目录](#目录)
  - [特性概览](#特性概览)
  - [账号与登录](#账号与登录)
    - [登录方式](#登录方式)
    - [多账号](#多账号)
    - [数据目录](#数据目录)
  - [下载与安装](#下载与安装)
    - [关于发布者与代码签名](#关于发布者与代码签名)
  - [更新](#更新)
  - [编译与开发](#编译与开发)
    - [环境要求](#环境要求)
    - [常用命令](#常用命令)
    - [源码结构](#源码结构)
    - [发版前 README 检查](#发版前-readme-检查)
  - [运行要求](#运行要求)
  - [开源引用](#开源引用)
  - [免责声明](#免责声明)
  - [开源许可](#开源许可)

## 特性概览

- **登录与账号**：**安装后直接进入扫码登录**「内置临时应用身份，无需填写 `api_id / api_hash`」；自研二维码编码与渲染 `lib/core/qr_code.dart` + `lib/ui/qr_view.dart`，零第三方包，经 OpenCV 解码验证，由自研协议层 `auth.exportLoginToken` 生成登录二维码，手机 Telegram 扫码确认即登录；扫码页可切回手机号登录「`wait_phone → wait_code → wait_password`」，两步验证与邮箱验证按账号实际情况出现；邮箱验证已支持「邮箱地址 → 邮箱验证码 → 重新发送」，不再显示暂未实现。登录页不再有网络代理开关；内置线路异常时给出中文提示。
- **会话与聊天**：会话列表支持搜索与五类筛选「全部 / 未读 / 私聊 / 群组 / 频道」，筛选条为单条胶囊导航栏滑块「指示块随选中项滑动，文字高亮同步过渡」；未读数角标、连接状态「后台同步状态按已连接处理，不显示提示条」、日期分组与时间格式化；聊天气泡展示文本并支持发送文本；消息气泡提供长按或右下角 `…` 菜单，菜单贴着该消息位置弹出并自动避开屏幕边缘，不再从底部弹出；可复制文本、回复、编辑自己的文本消息、转发到其他会话、置顶 · 取消置顶与删除；转发弹窗顶部可实时搜索会话与收藏夹，并固定把「收藏夹」排在第一位；回复消息显示原消息引用，编辑后的消息标记「已编辑」，置顶消息显示置顶图标；消息正文与媒体说明文字里的链接可直接点击并用系统默认浏览器打开「支持 TDLib 文本实体与隐藏链接 `textEntityTypeTextUrl`，自动识别 `http/https/tg/mailto`、`www`、裸域名、邮箱与 `@用户名`，过滤危险协议并去掉句末中文标点」；频道 Timeline 帖子正文同样支持点击链接。
- **真实头像**：会话列表、会话头部、频道 Timeline、账号切换弹窗与设置页账号卡片读取 TDLib `chatPhotoInfo` / `profilePhoto` 的 `small` 文件，静默下载并圆形裁切显示；尚未加载或下载失败时回退到首字母色块，网络恢复后自动重试。
- **本地缓存**：会话列表与消息按账号持久化到 `accounts\<key>\` 下的 `ui_chats.json` 与 `ui_msgs_<chatId>.json`，冷启动有登录密钥与缓存时直接进入聊天页展示上次会话列表，不再停在启动页等连接；打开会话先渲染本地最近 80 条消息，Rust 核心在后台连接并同步覆盖，下载过的图片 · 文件 · 语音 · 视频 · 贴纸本地路径与翻译结果一并保留；就绪后延迟 1.2 秒按最近顺序后台预取最多 8 个常用会话各 40 条消息并落盘最近 80 条，不触发界面重建，最多保留 60 个会话消息缓存文件；网络搜索失败时自动回退本地缓存，离线也能搜索已缓存会话内容；若上次启动连接失败，后台同步会按已保存 auth key 自动重连；登出时清理界面缓存但保留登录密钥文件由 Rust 核心处理。
- **桌面托盘与系统通知**：Windows · Linux 默认开启「关闭窗口后驻留托盘」，关闭主窗口后继续后台接收消息，托盘图标提示未读数；新消息到达按通知总开关 · 会话静音 · 私聊 · 群组 · 频道与预览偏好过滤，桌面系统通知点击后恢复窗口并直达对应会话；托盘右键菜单提供「显示 Nagigram」与「退出」；Linux 桌面环境未提供托盘嵌入时关闭窗口直接退出。
- **媒体消息**：图片「`messagePhoto` 取最大尺寸并下载渲染，说明文字独立翻译；点击图片全屏预览，支持双指捏合、拖动、双击复位与桌面滚轮缩放」、文件「文件名 / 大小的文件卡片，下载后用系统默认程序打开」、语音「接收语音显示语音条，下载后交给系统播放器，气泡内提供「转文字」并展示 TDLib 识别结果与失败重试；会话附件菜单支持发送语音，Android 录音生成 M4A 语音消息，桌面选择本地音频以语音消息发送」、音频「音乐与音频消息卡片显示标题、歌手、时长与大小，下载后交给系统播放器并导出到下载目录」、视频「视频卡片自动加载缩略图，Android 通过本地 HTTP Range 服务边下边播并交原生 `VideoPlayerActivity` 播放，显示加载圈与缓冲提示，支持等比居中 · 铺满裁切与横屏 · 竖屏切换，其它平台下载后交给系统播放器」与贴纸「自动下载无气泡展示，同样支持点击全屏预览」；附件菜单新增「发送贴纸」支持按 emoji 或关键词搜索贴纸并发送；下载失败均显示原因与重试入口；下载完成按平台另存到 Telegram 原版目录，Windows · Linux 为系统下载目录下的 `Telegram Desktop`，Android 为公共下载目录 `Download/Telegram`；Android 通过 `FileProvider` 授权 URI 调 `ACTION_VIEW`。
- **消息翻译**：Turrit 风格多语言翻译：100+ 语言可搜索选择、任意文本翻译、消息逐条翻译与自动翻译「仅纯非目标语言文本自动翻译，目标语言及夹杂目标语言的文本跳过」、发送前翻译、输入框手动翻译；保护代码块、行内代码与 URL，长文本自动分段；原文隐藏链接（软链）的锚文本会随译文原位保留在句子内并保持可点击，不再使用独立「原文链接」区块；支持 8 家服务商「Google · DeepL · Microsoft · Yandex · Lingocloud 彩云小译 · YouDao 有道 · Sogou 搜狗 · Baidu 百度」，Google 免费直连默认，Lingocloud · YouDao · Baidu 在设置页填写 Token 或应用 ID · 密钥；网页外链正文翻译支持从聊天网页链接预览点「翻译网页正文」或设置页翻译工具「网页翻译」进入，抓取并清洗网页正文后支持查看原文、复制译文与打开原网页；界面明确提示消息文本与网页正文会发送到所选第三方翻译服务。
- **广告过滤**：Rust 侧完成关键词匹配「不区分大小写、按行分隔」，命中消息折叠为「已按广告过滤规则隐藏 · 显示」，可随时展开；设置页可开关并编辑规则。
- **隐私检测**：查询手机号可见性、最后上线时间、头像可见性、语音视频通话、通过手机号找到我 5 项隐私设置并给出 40–100 评分，可一键改为「所有人 / 联系人 / 不允许」「真实调用 `setUserPrivacySettingRules`」。
- **应用内更新**：设置页「关于与更新」卡片提供更新渠道「仅非预发布 / 包含预发布」与「接收更新通知」开关；启动后 10 秒在后台静默检查，发现新版本且开启「接收更新通知」时弹窗提示「新版本 · 当前版本」，同一版本只提示一次，点「去更新」进入「我的 → 关于与更新」；支持手动检查、应用内下载与进度展示：检查中与已是最新时右侧始终显示当前版本号，并保留独立进度圈，忙碌状态只禁止点击不变灰；发现新版本后右侧显示「大小 | 点击更新」，下载中标题显示「正在下载 XX%」并保留该值与进度圈，校验 · 安装阶段显示对应状态；检查失败 · 已是最新 · 下载失败在更新行下方显示红字提示，渠道切换不自动触发检查；更新渠道作为持久配置保存，升级到正式版后保持用户原来的测试 · 正式版渠道，不随安装包类型切换；下载完成强制校验 GitHub asset 的 SHA-256，校验通过后按平台调起安装「Windows 静默安装、Android 安装器、Linux deb 安装」，校验失败自动删除临时文件并提示重试。
- **主导航 · 联系人 · 发现**：一级导航参照 Turrit 与原版 Telegram 收敛为四项「聊天 · 联系人 · 发现 · 我的」，桌面 NavigationRail 与移动底部 NavigationBar 同步；联系人页从 TDLib 加载真实联系人列表，支持按手机号新建联系人「国际区号 + 号码，演示模式在本地生效」与删除联系人「带二次确认，不删除聊天记录」；发现页包含「内容搜索 · 视频集合 · 频道订阅 · 音乐播单」，进入后显示返回按钮；视频集合、频道订阅与网盘不再重复占用底部主导航。
- **全局标签与内容搜索**：点击聊天或收藏里的 `#标签` 优先拦截 `tg://hashtag` 并进入全局标签搜索页，提供「此聊天 · 我的聊天 · 公开帖子」三页签、搜索结果与消息跳转；「我的聊天」通过 `searchMessages` 的 `chat_list: null` 搜索全部非私密会话含归档，「公开帖子」通过 `searchPublicMessagesByTag` 搜索公开频道帖子并补全频道资料，从聊天内点标签保留「此聊天」并默认停在「我的聊天」，结果页显示命中总数；发现页「内容搜索」进入全站关键词搜索页；标签搜索翻页固定 `offset: 0` 与 `from_message_id` 游标，已修复 TDLib `Parameter offset must be non-positive` 报错。
- **频道 Timeline**：聚合已加入频道「最多 12 个」各自最近消息，按时间倒序合成信息流「每页最多 40 条」，支持图片预览、单条翻译、刷新、底部「加载更多」游标分页，以及点卡片标题跳转到对应频道会话；订阅 `updateNewMessage` 实时插入新频道帖并显示「新」徽标，按账号记住各频道已读位置并显示「上次看到这里」分隔线，打开频道自动标记已读，顶部提供「全部已读」；发现页入口标题为「频道订阅」。
- **视频**：通过 TDLib `searchMessages`「`searchMessagesFilterVideo`」跨主会话列表聚合视频消息，按时间倒序分页；网格卡片显示视频缩略图、时长、来源会话与日期，点封面按需下载并交给系统播放器打开，点来源会话跳转到聊天页；Android 边下边播时由原生 `VideoPlayerActivity` 显示加载圈与缓冲提示，支持等比居中 · 铺满裁切与横屏 · 竖屏切换；缩略图后台静默下载，失败保留渐变占位。
- **音乐播单**：通过 TDLib `searchMessages`「`searchMessagesFilterAudio`」跨主会话列表聚合音频消息，按时间倒序分页展示序号、标题、歌手、来源会话、时长与大小；支持下拉刷新、刷新按钮与加载更多，点击条目下载并由系统播放器打开，再次点击已下载条目直接播放；会话气泡、我的收藏、下载管理、存储空间统计与本地缓存清理同步支持音频消息。
- **网盘与收藏**：顶部导航栏滑块只保留「收藏 / 文件 / 图片」三页签，去掉与主导航重复的视频页签，支持左右滑动切换并在首尾把横滑交给一级页签；「我的」页新增「我的内容」入口「我的收藏 · 网盘文件」，分别直达收藏与文件页签；收藏读取 Saved Messages 并分页，收藏图片与视频自动下载并内联显示缩略图或封面，加载中显示圆圈，点按进入大图或播放器，无需点击后才看到；收藏时间线对齐 Turrit 日期分组 · 右侧紫色气泡 · 可点击 `#话题` · 时间与 ✓；收藏文本中的链接可直接点击打开；文件与图片通过 TDLib `searchMessages` 聚合跨会话媒体「`searchMessagesFilterDocument / Photo`」，支持下载后交给系统程序打开，图片显示缩略图并支持点击全屏预览与按需下载；列表支持「加载更多」游标分页并修复 `offset` 报错。
- **多账号**：左下角头像打开账号切换弹窗，支持切换、添加与移除「移除需确认，至少保留一个账号」；每个账号拥有独立 TDLib client 与 `accounts\<key>\` 数据目录，当前账号与账号列表持久化在 `config.kv`。
- **Material 3 与莫奈取色**：跟随系统 / 浅色 / 深色三档主题，设置页「外观」提供可选的「动态取色」开关「默认关闭」：Android 12+ 取系统壁纸莫奈主色，Windows 取系统主题强调色，Linux 取 GNOME 强调色，不可用时回退品牌紫 `#8B5CF6`；所有主题统一用 `ColorScheme.fromSeed` 的 `tonalSpot` 生成；设置页「关于」提供可点击的「GitHub 仓库」入口，打开 `ciaotanjiajun/Nagigram` 项目仓库；品牌标识沿用音乐项目同款 **Monet 扁平淡紫配色**，并直接采用 **Telegram 官方 logo 的纸飞机几何与相对位置**「官方 `0 0 240 240` 三段路径整组等比缩放 0.895 倍并平移居中，不改变形状、折面比例与内部相对位置，母版外接框约 48.3% 宽 × 39.9% 高、中心对齐画布正中」：`#EADDFF` 浅紫圆角方形底「圆角 22.65%」 + `#625B71` 深藕荷主翼 + 同色系浅折翼与尾翼；由统一脚本从同一 1024 母版生成，**Windows `.ico`、Android 传统图标与 Linux hicolor 各尺寸三端共用同一套母版与几何**；Android 8–11 使用传统 mipmap PNG，Android 12+ 使用矢量前景 `drawable/ic_launcher_foreground.xml`「保留官方 240 坐标系三段路径；因 108dp 前景层只有中央 72dp 可见，前景再按 72/108 等比缩小到 0.5967 倍并平移居中，纸飞机仍占可见图标约 48.4%，最远点约 22.2dp，稳落在 66dp 安全圆内，折面用 `fillAlpha` 叠加主题色」，Android 13+ `monochrome` 使用独立单色矢量层，`values-v31` / `values-night-v31` 跟随系统动态取色 `@android:color/system_*`；登录页与桌面侧栏的应用内标识也使用同一 `assets/app_icon.png`。
- **我的 · 设置页**：参照音乐 App 的分组卡片风格，「我的」页包含账号卡片 · 我的内容 · 外观 · 翻译 · 广告过滤 · 隐私与安全 · 通知与存储 · 设备 · 关于与更新；只保留主要入口，不堆叠数据目录 / 日志 / 版本小字与设置项副标题；分组图标统一为圆形中性底 + 主题色实心图标；账号卡片与验证码页手机号脱敏显示「前三位 + **** + 后四位」；退出登录收进账号切换弹窗；下载完成文件按平台另存到系统下载目录：Windows · Linux 使用 Telegram 官方桌面客户端目录 `Telegram Desktop`，Android 使用官方移动端目录 `Telegram`，即公共 `Download/Telegram`；通知管理在 Windows · Linux 提供「桌面端」分组与关闭驻留托盘开关，Android 已接入 FCM 离线推送。
- **设备管理与扫码关联**：设置页「设备」分组只保留「设备管理」一个入口，避免两个入口都跳到设备管理页；设备管理页展示「此设备」真实型号、系统版本、应用版本与在线状态，并通过自研协议层 `getActiveSessions` 列出活跃会话「设备名、应用版本、位置、IP、相对活跃时间」，支持退出单个会话或退出其他所有设备；页内顶部提供「扫码关联桌面设备 / 粘贴链接关联桌面设备」按钮，Android 直接拉起原生相机扫码，桌面端提供粘贴二维码链接弹窗，确认后调用 `confirmQrCodeAuthentication` 关联设备并刷新会话列表。
- **三端支持与响应式布局**：Windows、Android 与 Linux 使用同一套 Material 3 界面；桌面「Windows / Linux」为左侧 NavigationRail 两栏「会话列表 + 聊天」，手机「Android」为底部 NavigationBar 单栏，一级导航均为「聊天 · 联系人 · 发现 · 我的」，列表与聊天页切换带返回键与系统返回手势；登录页尊重顶部安全区与底部手势区。
- **滑动切换页签**：参照音乐 App 的操控逻辑，一级四页签「聊天 · 联系人 · 发现 · 我的」使用保活 `PageView` + 底层原始指针监听，点选与横滑都同帧跳页；左滑或右滑超过 64dp 且水平位移明显大于垂直位移即切换，首尾自动停住；聊天筛选页签与网盘三页签同样支持左右横滑，未到首尾时由内部消费，到达边界后再切换一级页签；手机打开聊天详情时不触发一级页签切换；桌面鼠标拖选文本不会误切页签。
- **演示模式**：`NAGIGRAM_DEMO=1` 使用内置示例数据预览完整界面，`NAGIGRAM_DEMO=qr` 自动进入扫码登录页预览；演示数据写入独立目录，不污染真实账号数据。
- **当前阶段**：频道 Timeline、视频集合、音乐播单与网盘已接入真实 TDLib 搜索聚合；四页主导航、发现页内容搜索、会话内消息搜索、相册多图多视频聚合、消息多选复制 · 转发 · 删除、收藏媒体内联预览、全局标签搜索、音频消息、语音消息转文字、应用内媒体播放器与连续播放队列、最近通话、并行分片下载加速、会话内语音录制与发送、网页外链正文翻译、消息回复 · 编辑 · 删除 · 转发 · 复制 · 置顶、转发会话搜索与收藏夹入口、消息菜单贴消息弹出、联系人新建与删除、发送图片 · 视频 · 语音 · 音频 · 文件、会话资料页与群成员管理、个人资料编辑、Timeline 实时增量与已读位置以及邮箱登录验证已上线；多图与多视频相册发送、投票与测验、草稿本地与服务端持久化、消息删除范围选择、位置与地点消息、更新渠道持久保持、贴纸搜索与发送、定时发送与定时消息管理、投票结果手动刷新、应用锁；Windows · Linux 桌面托盘与系统通知、离线缓存搜索已上线；Telegram 语音 · 视频通话尚未完成。

## 账号与登录

### 登录方式

- **扫码登录**：首次安装或未登录时直接进入扫码页，无需申请或填写 API 凭据；走 TDLib `requestQrCodeAuthentication`，收到 `authorizationStateWaitOtherDeviceConfirmation.link`「`tg://login?token=...`」后用自研 QR 编码器渲染二维码，手机 Telegram 扫码确认即进入主界面；二维码过期或需要重新获取时可在登录页刷新；网络较慢导致请求先超时时仍停在扫码页等待，连接恢复后自动出码；
- **手机号登录**：在扫码页点「改用手机号登录」后立即切到手机号输入页，后台静默结束待确认的扫码会话并等待 TDLib 真正进入 `authorizationStateClosed` 后再重建 client，避免旧登录状态未清理导致新会话直接退出；手机号页右上角始终保留「扫码登录」按钮，点击后立即回到扫码页并可反复互切；两步验证与邮箱验证按账号实际情况出现；
- **应用身份**：`lib/core/builtin_api.dart` 内置临时过渡凭据「TDLib 官方示例 `94575`」；旧版 `config.kv` 里的 `api_id / api_hash` 不再参与启动；取得自有凭据后替换这两个常量重新打包即可，无须改界面。

### 多账号

- 账号列表保存在 `config.kv` 的 `account_keys`，当前账号保存在 `active_account`；
- 真实模式下每个账号独立维护一份自研协议层会话，数据与文件位于数据目录的 `accounts\<key>\` 下，切换账号只切换界面绑定的账号对象，不注销服务器会话；
- 添加账号后进入登录页，可随时「返回原账号」取消添加；移除账号只从本机列表移除并销毁 client，不注销服务器会话、不删除本地缓存。

### 数据目录

- Windows：`%LOCALAPPDATA%\Nagigram\`「`config.kv` 配置与账号列表、`logs\app.log` 应用日志、`accounts\<key>\` 各账号数据、`demo\` 演示素材」
- Android：`/data/user/0/im.rinagi.telegram_client/files/Nagigram/`
- Linux：`${XDG_DATA_HOME:-~/.local/share}/Nagigram/`
- 每个账号目录 `accounts\<key>\` 下，`mtproto_auth.bin` 为 Rust 核心保存的登录密钥；`ui_chats.json` 与 `ui_msgs_<chatId>.json` 是界面本地缓存的会话列表与最近消息，用于冷启动优先展示。
- 演示模式使用独立目录 `NagigramDemo`「Windows `%LOCALAPPDATA%\NagigramDemo\`」，与真实数据隔离。

## 下载与安装

到 [Releases](https://github.com/ciaotanjiajun/Nagigram/releases) 取最新版本：

| 资产 | 说明 |
| --- | --- |
| `Nagigram-Setup-<version>-x64.exe` | Windows x64 安装版「推荐」：Inno Setup 7 安装包，中文向导，创建开始菜单与可选桌面快捷方式，重复安装自动静默卸载旧版 |
| `Nagigram-Windows-<version>-x64.zip` | Windows x64 便携版：解压到任意目录后直接运行 `Nagigram.exe` |
| `Nagigram-Android-<version>-arm64.apk` | Android arm64-v8a 安装包 |
| `Nagigram-Linux-<version>-amd64.deb` | Linux amd64 安装包，适用于 glibc 2.35 及以上的 x86_64 桌面发行版，安装后提供 `nagigram` 命令、桌面菜单项与图标 |
| `Nagigram-Linux-Portable-<version>-amd64.tar.gz` | Linux amd64 便携版：完整运行目录打包，保留可执行权限，解压后为单一顶层目录 |

- 全部资产文件名首字母大写为 `Nagigram`，并显式标注实际构建架构：Windows 用 `x64`，Android 用 `arm64`，Linux 用 `amd64`；Android 只发布 APK，不提供便携包。
- Windows 安装包支持静默安装「`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`」与 `/DIR=<目录>` 指定安装位置；默认按当前用户安装「`PrivilegesRequired=lowest`」，也可在向导中提权为所有用户安装。
- Windows 安装版与便携版使用同一份运行目录，包含 `Nagigram.exe`、`telegram_core.dll`、Flutter 运行库与 `data/`；便携版无需安装即可运行。
- Linux 使用 `sudo apt install ./Nagigram-Linux-<version>-amd64.deb` 安装；`Depends` 声明的 GTK、GLU、`xdg-utils` 等依赖由包管理器自动解析。
- Linux 便携版解压运行：`tar -xzf Nagigram-Linux-Portable-<version>-amd64.tar.gz`，进入解压出的单一顶层目录后执行 `./nagigram`。

### 关于发布者与代码签名

- **Windows**：安装包与 `Nagigram.exe` 的版本信息中，发布者「AppPublisher | CompanyName」为 `Rinagi`，版权为 `Copyright (C) 2026 Rinagi`。当前未购买商业 Authenticode 代码签名证书，安装包与 exe 均为未签名「NotSigned」状态，首次运行时 SmartScreen 会提示「Windows 已保护你的电脑」，点「更多信息 → 仍要运行」即可。
- **Android**：release 构建使用共享的 Android 通用正式 keystore 签名「PKCS12 | alias `android` | APK Signature Scheme v2」，密钥、口令与模板统一保存在私有仓库 `ciaotanjiajun/Software-Secrets`；不使用 debug 签名兜底，`android/key.properties` 缺失或 keystore 文件不存在时构建直接失败。当前证书 SHA-256 指纹为 `93:7E:7B:A4:A4:61:60:E4:E6:1C:62:91:F9:6C:D3:F4:B6:28:BE:7A:30:5A:37:44:89:6B:21:77:3C:57:80:50`，与 Music 同一张证书。

## 更新

各版本的更新内容与下载见 GitHub [Releases](https://github.com/ciaotanjiajun/Nagigram/releases)。

- **版本口径**：与音乐仓库一致的日期制 CalVer：三段版本为 `日期`「如 `2026.12.26`」，四段版本为 `日期.当天第N版`「如 `2026.12.26.1`」；`pubspec.yaml` 写 `日期+YYYYMMDD0N`；
- **发布规则**：每次修复版本先发布为 GitHub Pre-release，由每日定时任务把最后一个预发布转为三段版本；版本类型只通过 tag 与 GitHub Pre-release 标记区分；
- **当前**：`2026.12.31.20` 补齐贴纸 · 定时消息 · 投票刷新与应用锁：聊天附件菜单新增「发送贴纸」，支持按 emoji 或关键词搜索贴纸并以文档贴纸发送；新增「定时发送」支持 1 小时后 · 3 小时后 · 明天 09:00 · 明天 20:00 与自定义时间，新增「定时消息」列表可查看并取消待发送消息；投票消息支持手动刷新 `messages.getPollResults`；设置页「消息与隐私」新增应用锁，可设置 PIN 并在应用进入后台后重新解锁；新增 `test/sticker_schedule_lock_test.dart` 6 项测试，全量 239 项单测通过。
- **上一版**：`2026.12.31.19` 补齐群聊互动与聊天输入体验：相册支持一次选择最多 10 个图片或视频批量发送，投票与测验支持创建 · 投票 · 多选提交 · 测验正确答案与解析展示，输入框草稿在本地与服务端双持久化，删除消息可选择「仅删除本地」或「对所有人删除」，并解析展示位置与地点消息及地图入口；修复升级正式版后更新渠道被重置为正式版，渠道现作为持久配置首次落盘并在安装前写盘，旧版无记录用户可通过上次提示过的测试版版本保持测试版渠道；全量 233 项单测通过。
- **上一版**：`2026.12.31.18` 补齐 Windows · Linux 桌面托盘与系统通知，并升级本地缓存：默认关闭窗口后驻留托盘，托盘显示未读数与未读提示，新消息按通知偏好过滤后弹系统通知，点击通知恢复窗口并直达会话；托盘右键菜单可显示或退出。本地缓存最多保留 60 个会话消息文件，连接就绪后后台分批预取最近 8 个常用会话各 40 条消息并落盘最近 80 条，不打断当前界面；网络搜索不可用时回退本地缓存，离线也能搜索已缓存内容；新增桌面宿主通道与缓存方法测试，全量 222 项单测通过。
- **上一版**：`2026.12.31.17` 补齐对标 TDLib 的界面本地缓存，冷启动不再空等连接：有登录密钥与会话缓存时直接进入聊天页展示上次的会话列表与未读数；打开会话先同步渲染本地最近 80 条消息与已下载媒体路径，再在后台连接同步并用服务端数据覆盖；会话列表与最近打开过的会话消息在变化后节流写盘，登出清理界面缓存并保留登录密钥；Rust 核心在无连接但存在 auth key 时允许后台同步调用现场重连，上次启动失败后无需重启即可自动恢复。新增本地缓存单元测试，全量 221 项单测通过。
- **上一版**：`2026.12.31.16` 修复通知与群聊图片下载并优化直连连接：Android 注册 256 字节推送密钥，按 Telegram 官方 MTProto 2.0 解密 FCM 加密负载「p」后解析「loc_key · loc_args · custom」，「设置」「私聊」「群聊」通知不再统一显示「收到一条新消息」；聊天照片「inputPhotoFileLocation」携带真实最大尺寸「thumb_size」，文件分块严格按 4096 对齐并限制在 1MB 边界内，修复群聊图片「图片下载失败：LIMIT_INVALID」；直连连接改为并发探测多入口并按真实 MTProto 往返择优，连接慢时不再被单一固定 IP 阻塞。全量 218 项单测通过。
- **上一版**：`2026.12.31` 移除自动「免代理」线路与启动页强制停留：删除 Dart 侧自动拉取公开 MTProxy 节点 · 测速 · 后台切换逻辑与对应测试，Rust 启动不再读取历史代理配置，直接直连 Telegram；`main.dart` 去掉 900ms 最短启动页展示，仅在账号确实处于连接中时显示加载页，就绪即进入主页。全量 218 项单测通过。
- **上一版**：`2026.12.30.14` 曾恢复启动页最短展示并调整免代理缓存线路；该版本中的自动代理与启动页强制停留已由 `2026.12.30.15` 移除。全量 221 项单测通过。
- **上一版**：`2026.12.30.13` 聊天图片下载按 4096 对齐分块请求修复 `LIMIT_INVALID`；设备管理页移除说明小字与「项目主页」；候选线路并发流式获取并缩短超时，启动复用缓存线路不再二次 `enableProxy`；离线通知解析 Telegram `loc_key` · `loc_args` · `custom` 模板；新增消息表情回应与 `updateMessageReactions` 实时同步。全量 221 项单测通过。
- **上一版**：`2026.12.30.12` 代理配置持久化到账号目录，启动直接复用上次可用线路；修复首次直连失败时自动代理无法接管、重连后不补发授权就绪与连接慢；头像按 `photo.dc_id` 直连对应数据中心下载；修复 `getMe` 超时导致「未获取到账号信息」。全量 218 项单测通过。
- **上一版**：`2026.12.30.3` 修复会话历史仍卡顿与部分群组没有更早历史：聊天页首屏历史尚未返回时不再把空列表误判为历史已到头，打开会话完成后恢复翻页并补满视口；自动补页只在内容不足一屏时触发，滚到最上端改为单页加载；群组匿名管理员等频道发送者资料请求增加去重缓存。全量 208 项单测通过。
- **上一版**：`2026.12.30.2` 修复视频边下边播卡顿与返回会话历史缺失：视频流服务只在 Range 请求开始且目标位置尚未缓存时切换一次 TDLib 下载 offset，等待续传期间不再反复切 offset，避免每个缓冲等待周期重置下载造成卡顿与下载无法完成；聊天页在布局完成后自动补齐更早历史，列表不足一屏时也会继续向上翻页，返回前台时校准回到底部并按需补页，不再只剩最新消息。全量 207 项单测通过。
- **上一版**：`2026.12.30.1` 修复会话历史分页与自动翻译判定：向上翻历史时，即使 TDLib 单页返回少于请求条数，只要带回更早消息就继续允许翻页，不再提前停在半截历史；自动翻译前本地判定文本语言，仅纯非目标语言自动翻译，中文等目标语言以及目标语言夹杂其他语言的消息跳过，手动翻译不受影响；新增 `test/language_detect_test.dart` 与 `test/chat_history_logic_test.dart` 10 项回归，全量 204 项单测通过。
- **上一版**：`2026.12.30` 正式版补齐应用内媒体播放器与连续播放队列、最近通话与并行分片下载加速：新增 Android MediaPlayer · Windows winmm MCI · Linux mpv / ffplay 三端音频引擎与共享播放控制器，音乐播单 · 聊天语音 · 音频 · 收藏 · 下载管理统一进入应用内播放器，支持自动下一首 · 进度拖动 · 队列管理与主页迷你播放条；解析 TDLib `messageCall` 并接入 `searchCallMessages` 与发现页「最近通话」页面；更新器下载支持 4 连接并行分片，设置「下载加速」同步提高 TDLib 媒体下载优先级并预取后续音频；全量 194 项单测通过。
- **上一版**：`2026.12.29.3` 统一一级页面标题位置并移除设置页顶部品牌文字：新增共享 `AppPageHeader`「行高 70 · 左上内边距 24 · 18 · 标题 24px 粗体 · 尾部操作区距右 16」，聊天 · 联系人 · 发现 · 我的四页统一改为该页头，内容区从页头下方同一位置开始；设置页「我的」顶部不再显示「Nagigram」文字，仅保留「关于与更新」首行的 `BrandMark` 与完整关于标题，登录页 `BrandMark` 不变；新增 `test/page_header_test.dart` 并更新品牌与聊天标题回归断言，全量 185 项单测通过。
- **上一版**：`2026.12.29.2` 统一应用内顶部品牌规范：桌面左侧 `NavigationRail` 顶部移除 44dp `BrandMark` 与占位，导航项从顶部开始；设置页「我的」顶部移除 28dp 圆形 `BrandMark`，保留左对齐「Nagigram」文字；登录页 56dp `BrandMark` 与「关于与更新」首行 38dp 圆形 `BrandMark` 保留，系统桌面图标与通知图标不变；新增 `test/brand_mark_test.dart` 静态回归断言，全量 183 项单测通过。
- **上一版**：`2026.12.29` 修复消息 · 视频与页签核心体验：`SlidingTabBar` 官方 `TabBar` 增加全透明 `overlayColor` 与 `NoSplash`，点击只保留胶囊指示块滑动与文字选中态；回复消息解析 TDLib `reply_to` 内置原文 · 引用与作者，目标消息未加载时不再显示「原消息」；三端视频统一走本地 HTTP Range 流服务，预取 MP4 `moov` 元数据并支持下载 offset 切换与拖动续传，实现真正边下边播；会话向上滚动自动分页加载更早历史并保持阅读位置，返回聊天列表恢复上次滚动位置；新增视频流与交互回归测试，全量 182 项单测通过。
- **上一版**：`2026.12.28.17` 统一弹出菜单与页签细节：聊天长按消息菜单移除淡入 · 缩放与 140ms 过渡，改为零动画首帧整卡展开，保留锚定定位 · 避屏 · 滚动 · 无障碍语义与触感反馈；`SlidingTabBar` 补 `indicatorWeight: 0` 与 `indicatorPadding: EdgeInsets.zero`，标签用 `FittedBox` 单行缩放并统一 `labelPadding`，浅深色主题 · 320 · 360 · 412 窄宽与 1.0 · 1.3 倍字体矩阵下核对标签垂直居中；全仓库确认无 `MenuAnchor` · `DropdownMenu` · `DropdownButton` 与实际 `SegmentedButton` 调用，4 处 `PopupMenuButton` 与 1 处 `showMenu` 均关闭展开动画并新增回归约束；全量 178 项单测通过。
- **上一版**：`2026.12.28.16` 补齐会话内语音录制发送与网页外链正文翻译：新增 `core/voice_recorder.dart` 与 `ui/voice_record_sheet.dart`，Android 通过原生 `MediaRecorder` 录制 M4A 并申请麦克风权限，桌面端附件菜单选择本地音频以 TDLib `inputMessageVoiceNote` 发送，附件顺序调整为图片 · 视频 · 语音 · 音频 · 文件 · 联系人；新增 `core/web_page_translator.dart` 与 `ui/web_translate_page.dart`，聊天网页链接预览提供「翻译网页正文」入口，设置页翻译工具新增「网页翻译」，支持抓取网页、清洗正文、查看原文、复制译文与打开原网页；全量 176 项单测通过。
- **上一版**：`2026.12.28.15` 修复倒序消息列表阅读历史时来新消息内容跳动：倒序列表消息项增加稳定 `ValueKey` 与 `findChildIndexCallback`，插入新消息时保持原气泡复用并更新滚动范围；非底部收到新消息不再自动跳底，而是按新增高度同步补偿滚动偏移，保持屏幕上的历史消息位置不动；滚动跟随与补偿改为布局完成后直接执行，避免嵌套帧回调延迟；新增倒序列表可见位置回归测试，全量 169 项单测通过。
- **上一版**：`2026.12.28.14` 修复打开会话时消息记录上移：普通聊天消息列表改为 `reverse: true` 倒序列表，最新消息直接位于底部，移除首帧后强制 `jumpTo(maxScrollExtent)` 造成的整屏上移；回到底部改为回到偏移 0，历史阅读位置按距底部距离记忆，站内链接聚焦消息仍保留独立定位列表；新增倒序下标与距底部阈值测试，全量 167 项单测通过。
- **上一版**：`2026.12.28.13` 修复附件菜单仍然逐项渐显：聊天页附件 `PopupMenuButton` 与联系人操作 · 隐私设置同类菜单全部传入 `AnimationStyle.noAnimation`，点击后首帧整块直接展开，不再慢慢弹出；新增 `test/instant_popup_menu_test.dart` 回归测试，全量 166 项单测通过。
- **上一版**：`2026.12.28.12` 修复联系人名片无手机号发送与视频时长显示 0:00：联系人未公开手机号时不再报错，改发可点击的 Telegram 主页链接或用户链接，名片选择器搜索支持用户名并提前提示链接发送方式；Android 读取视频时长与宽高并随 TDLib `inputVideo` 元数据发送，消息内容更新时同步刷新视频与音频时长；新增联系人分享测试并扩展媒体发送测试，全量 164 项单测通过。
- **上一版**：`2026.12.28.11` 补齐发送视频 · 音频消息与会话资料 · 群成员管理：会话附件菜单新增「发送视频」「发送音频」，顺序为图片 · 视频 · 音频 · 文件 · 联系人，统一 `LocalMediaKind` 与三端文件过滤，真实模式走 TDLib `inputMessageVideo` · `inputMessageAudio`；新增会话资料页与个人资料编辑，私聊可复制用户名 · 手机号 · 简介，群组与频道可编辑简介 · 复制或生成邀请链接 · 查看成员 · 管理员按 `@username` 添加成员 · 退出会话，设置页账号分组新增「个人资料」可改昵称 · 姓氏 · 简介 · 头像；新增媒体发送与资料模型测试，全量 160 项单测通过。
- **上一版**：`2026.12.28.10` 页签全部改用 Flutter 官方 Material `TabBar` 并补齐中文本地化与存储统计：移除自绘 `SlidingTabBar` 滑块，保留胶囊外观与横滑联动；接入 `flutter_localizations` 中文 Material 文案，聊天服务消息改为中文描述并把未知类型统一为「[系统消息]」；聊天页加号菜单改为整块瞬间展开；存储空间管理改用 TDLib `getStorageStatistics` 统计真实媒体占用并修正顶层目录归类，清理缓存改走 `optimizeStorage`；新增存储统计与服务消息测试，全量 148 项单测通过。
- **上一版**：`2026.12.28.9` 统一触感反馈并复用 Music 的 `TouchFeedback` 入口：新增 `lib/ui/touch_feedback.dart`，把分散的 `HapticFeedback` 调用统一收敛为页签 · 导航 · 菜单选择 · 开关的 `selection`，长按会话与消息 · 删除确认的 `heavy`，桌面端自动 no-op；聊天列表长按关闭 InkWell 默认震动，避免双重触感；会话操作菜单 · 消息操作菜单 · 设置行与开关统一接入 `TouchFeedback.onTap` · `onChanged`；新增 `test/touch_feedback_test.dart` 3 项测试，全量 145 项单测通过。
- **上一版**：`2026.12.28.8` 调整页面切换动画并补齐会话管理：一级页签切换改为与 Music 同款的同帧跳页加 180ms 整页淡入，移除聊天列表与聊天页之间横滑叠化；从联系人 · 发现页或站内链接打开聊天后，返回时回到来源页签；会话长按新增操作菜单，支持置顶 · 静音 · 标记已读或未读 · 归档或取消归档 · 删除会话，主列表新增已归档入口与归档列表，静音图标与手动未读圆点同步展示；新增 `test/chat_management_test.dart` 5 项测试，全量 142 项单测通过。
- **上一版**：`2026.12.28.7` 修复长按消息菜单逐项出现并补齐联系人名片收发：长按菜单改为自绘锚定气泡弹窗，整张卡片只保留一个统一淡入缩放动画，所有菜单项同时出现，位置仍贴按压点或 `…` 按钮并避屏；新增 `messageContact` 联系人名片解析与聊天气泡名片卡片，点击打开对应私聊；聊天附件菜单新增「发送联系人」，支持搜索联系人并通过 TDLib `inputMessageContact` 发送，保留回复引用；新增长按菜单整卡动画测试与 4 项联系人名片解析测试，全量 137 项单测通过。
- **上一版**：`2026.12.28.6` 补齐多视频相册聚合 · 会话内搜索 · 消息多选与更新行状态修复：解析 TDLib `media_album_id`，把连续的图片与视频消息合并进同一个相册气泡，网格展示并保留单个视频播放 · 长按菜单 · 多选批量操作；聊天页右上角新增会话内搜索，按关键词查找当前会话消息并跳转定位；消息菜单新增「多选」，支持批量复制 · 转发 · 删除；更新行在下载 · 校验 · 安装期间右侧改为「大小 | 下载中」「大小 | 校验中」「大小 | 安装中」，不再残留「点击更新」；标题行状态胶囊改为只占自身宽度，加号贴右不再在右侧留空；免代理新增 jsDelivr · fastly.jsdelivr · gh-proxy 镜像源与 16 个 FakeTLS 内置节点快照，公共列表全不可达时自动改用快照测速；全量 132 项单测通过。
- **上一版**：`2026.12.28.5` 接入 FCM 离线推送链路并补齐连续反馈：Android 集成 Firebase Messaging · 通知渠道与权限 · Token 注册到 TDLib `registerDevice` 与通知点击直达会话；通知管理页新增「FCM 离线推送」状态组，提供 `_setup/configure_fcm.ps1` 配置入口；联系人页在 `getContacts` 为空或失败时回退展示已有私聊并给出提示；转发弹窗取消搜索框自动聚焦；消息长按改为松手后按手指位置弹出，菜单支持复制全文 · 选择文字，并先收起输入法；顶部页签切换补震动反馈；会话输入区新增附件菜单，支持跨平台选择本地图片与文件并发送。全量 117 项单测通过。
- **上一版**：`2026.12.28.4` 消息菜单贴消息弹出 · 转发搜索与收藏夹 · 联系人与 Timeline 补齐：消息操作菜单改为贴消息或 `…` 按钮弹出并避边；转发弹窗支持搜索且「收藏夹」固定首位；`ChatsListHeader` 固定高度 70，连接状态胶囊内联显示，不再下推搜索框与会话列表；联系人支持加载真实联系人 · 按手机号新建 · 删除确认；Timeline 支持实时新帖 · 「新」徽标 · 「上次看到这里」分隔线 · 已读位置；全量 115 项单测通过。
- **上一版**：`2026.12.28` 对齐 Music 检查更新并修复同步中布局下移：更新行在检查中 · 已是最新时始终保留当前版本号与独立进度圈，检查失败与下载失败改为行下红字，渠道切换不自动检查，启动静默检查不再被通知开关拦截；连接状态 `connectionStateUpdating` 按已连接处理，「同步中」不再插入提示条推下搜索框与会话列表；新增 6 项更新行为测试，全量 102 项单测通过。
- **上一版**：`2026.12.27.14` 补齐音频消息与发现页音乐播单：解析 TDLib `messageAudio` 并新增音频气泡，展示标题、歌手、时长与大小，支持下载与系统播放器打开；发现页音乐播单从空状态改为真实列表，通过 `searchMessagesFilterAudio` 跨会话聚合、分页、刷新并支持下载播放；我的收藏、下载管理、存储空间统计与本地缓存清理同步支持音频；演示模式加入 3 条音频消息；新增 3 项音频字段单测，全量 96 项单测通过。
- **上一版**：`2026.12.27.13` 补齐消息操作与邮箱登录验证：消息气泡长按或点右下角 `…` 弹出操作菜单，支持复制文本、回复、编辑自己的文本消息、转发到其他会话、置顶 · 取消置顶与删除；发送回复时输入区显示原消息引用，聊天气泡展示回复引用、置顶图标与「已编辑」标记；登录页实现 TDLib 邮箱验证「输入邮箱地址 → 输入邮箱验证码 → 重新发送」，不再显示暂未实现；新增消息操作字段测试，全量 93 项单测通过。
- **上一版**：`2026.12.27.12` 对齐 Music 更新提示与设置页品牌标识：设置页手动检查更新发现新版本后不再弹出「再点一次下载更新」提示，更新行直接显示「发现新版本 X」与「大小 | 点击更新」，再点一次该行即开始下载安装；「关于与更新」首行改为 38dp 圆形 `BrandMark`，采用 Music 同款 `surfaceContainerHighest` 中性灰圆底加 `primary` 主题色纸飞机，保留 Nagigram 纸飞机图形，设置页顶部圆形 `BrandMark` 同步配色；新增 `BrandMark` 配色与更新行分隔符测试，全量 90 项单测通过。
- **较早版本**：`2026.12.27.11` 补齐标签搜索与译文软链：`HashtagSearchPage` 提供「此聊天 · 我的聊天 · 公开帖子」三页签，「我的聊天」改搜全部非私密会话含归档，「公开帖子」调用 `searchPublicMessagesByTag` 搜索公开频道帖子并补全频道资料，结果页显示命中总数；消息翻译与频道 Timeline 译文把原文隐藏软链的锚文本原位保留在译文句子内并保持可点击，移除独立「原文链接」区块；修正 `searchChatMessages` 参数与聊天标签翻页游标；新增 5 项译文软链测试，全量 88 项单测通过。
- **较早版本**：`2026.12.27.10` 对齐 Music 的启动更新弹窗：启动 10 秒后静默检查，发现新版本且开启「接收更新通知」时弹窗显示新版本与当前版本，同一版本只提示一次，点「去更新」进入「我的 → 关于与更新」；下载进度改为标题显示「正在下载 XX%」，右侧只保留圆形进度圈，校验与安装阶段补齐对应状态文案；新增更新提示与进度展示测试。
- **较早版本**：`2026.12.27.9` 修正各平台下载目录：Windows · Linux 保持 Telegram 桌面端官方目录 `Downloads/Telegram Desktop`，Android 改为原版移动端「保存到 Downloads」目录 `Download/Telegram`；新增下载目录契约测试。
- **较早版本**：`2026.12.27.8` 主导航收敛为四页「聊天 · 联系人 · 发现 · 我的」，新增联系人页与发现页「内容搜索 · 视频集合 · 频道订阅 · 音乐播单」；网盘去掉重复视频页签只保留「收藏 · 文件 · 图片」，「我的」页新增「我的内容」分组包含我的收藏与网盘文件；收藏图片与视频自动内联显示缩略图或封面；Android 视频播放器补加载圈 · 缓冲提示与横屏 · 竖屏切换；修复收藏与标签搜索翻页的 TDLib `offset` 报错，点击 `#标签` 进入全局标签搜索；移除 FCM 离线推送与最近通话的「未接入」空壳入口。
- **较早版本**：`2026.12.27.7` 集中修复连续反馈并补齐设置与聊天入口：翻译消息保留可点击译文链接，只显示译文时提供「原文链接」入口；手机横屏与窄屏统一单栏聊天布局，站内链接跳转支持返回原消息位置；Android 视频通过本地 HTTP Range 服务边下边播，原生播放器改为等比居中并支持「铺满 · 适应」切换；群聊显示发言人头像与昵称，切换页签时头像不再闪动；收藏页对齐 Turrit 日期分组时间线 · 右侧紫色气泡 · 可点击 `#话题` 与筛选；设置页品牌标识改为圆形底座，并新增下载管理 · 存储空间管理 · 通知管理 · 自动删除消息 · 隐私与安全 · Telegram 客服 · 下载加速；聊天列表右上新增「+」快捷菜单；设置与新增管理页全部移除小号副标题与说明小字。
- **较早版本**：`2026.12.27.6` 设置页顶部 · 桌面侧栏 · 登录页改用主题化 `BrandMark`；翻译设置新增「原文和译文」「只显示译文」可视化预览卡片与消息底部「显示原文 / 隐藏原文」；聊天视频整卡可点 · 自动加载缩略图 · 下载完成后自动播放，Android 新增原生应用内全屏 `VideoPlayerActivity`；手机窄屏进入聊天隐藏底部导航栏，页签 · 聊天与筛选切换加入淡入滑动动画；收藏条目行尾直接打开主链接，正文识别 `@用户名`。`2026.12.27.5` 收藏媒体携带链接时可直接打开或查看说明与全部链接，兼容 TDLib 1.8.72 `link_preview`；Telegram 站内 `t.me` · `telegram.me` · `tg://` 链接应用内跳转并定位目标消息，Android 接入默认打开能力并在设置页提供「默认打开链接」入口；应用内更新改为检查到更新后再点一次直接下载安装；图标按 Telegram 官方相对位置绕圆心校正并重新导出。

## 编译与开发

### 环境要求

- **Flutter** 3.50.x「Dart 3.14+」
- **Rust** 1.100.x「零第三方 crate，离线可构建」
- **零第三方协议依赖**：不再需要 TDLib 或 tdjson 动态库，只需按平台编译 `telegram_core` 动态库；Android 的 `libtelegram_core.so` 放在 `android/app/src/main/jniLibs/arm64-v8a/`
- **Windows**：Visual Studio Build Tools「C++ 工作负载」；无 MSVC 环境可使用 GNU target + `rust-lld` + `-C link-self-contained=yes` 构建 Rust 核心；Windows 安装包需要 **Inno Setup 7**「`ISCC.exe`」
- **Android**：Android SDK「compileSdk 36，minSdk 24」+ NDK 28.2.13676358 + JDK 17「`JAVA_HOME`」，并按 `android/key.properties.example` 填好 release keystore 配置
- **Linux**：`clang`、`cmake`、`ninja-build`、`pkg-config`、`libgtk-3-dev`、`dpkg-deb`、`python3` + Pillow「打包脚本生成各尺寸图标」

### 常用命令

以下命令从仓库根目录「即本 README 所在目录」开始执行。

#### Windows 端

```powershell
# 1. Rust 核心（输出 telegram_core.dll）
cd rust
cargo build --release
# 无 MSVC 环境：cargo build --release --offline --target x86_64-pc-windows-gnu
# 并设置 RUSTFLAGS="-C link-self-contained=yes"，链接器指向 rust-lld

# 2. 应用
cd ..
flutter pub get
flutter build windows --release   # 产物在 build\windows\x64\runner\Release\

# 3. 安装包（Inno Setup 7；脚本内路径按本机目录调整）
# 源目录指向包含 Nagigram.exe、telegram_core.dll 与 data\ 的运行目录
& "C:\Program Files (x86)\Inno Setup 7\ISCC.exe" tool\windows_setup.iss
```

把 Rust 动态库 `rust\target\release\telegram_core.dll`「或 `rust\target\x86_64-pc-windows-gnu\release\telegram_core.dll`」放到 exe 同目录即可。

#### Android 端

```powershell
# Rust 核心交叉编译为 arm64 动态库，输出 android/app/src/main/jniLibs/arm64-v8a/libtelegram_core.so
# （需安装 aarch64-linux-android target 与 NDK 28.2 链接器）

# release APK（arm64-v8a）；需 JAVA_HOME（JDK 17）与 android\key.properties 就位
flutter pub get
flutter build apk --release --target-platform android-arm64 --no-pub
# 产物：build\app\outputs\flutter-apk\app-release.apk
```

`android/app/build.gradle.kts` 强制 release 签名：缺少 `android/key.properties` 或 keystore 文件不存在时构建直接报错；`abiFilters` 只保留 `arm64-v8a`。

#### Linux 端

Debian | Ubuntu 系可先安装构建依赖：

```bash
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev dpkg-deb python3-pil
```

```bash
cd rust
cargo build --release --target x86_64-unknown-linux-gnu
cd ..
flutter pub get
flutter build linux --release
# 产物：build/linux/x64/release/bundle/
# 把 rust/target/x86_64-unknown-linux-gnu/release/libtelegram_core.so 复制到 bundle/lib/

# 打包 .deb 与便携 tar.gz「输出到 ../发布/，并解包校验图标主色 #EADDFF / #625B71、原生库与 desktop 文件」
bash tool/package_deb.sh
```

Linux 打包输出统一命名为 `Nagigram-Linux-<version>-amd64.deb` 与 `Nagigram-Linux-Portable-<version>-amd64.tar.gz`；Windows 端安装包输出 `Nagigram-Setup-<version>-x64.exe`，便携包输出 `Nagigram-Windows-<version>-x64.zip`；Android 只输出 `Nagigram-Android-<version>-arm64.apk`。

#### 自检

```bash
flutter analyze --no-pub lib test
flutter test --no-pub
dart run tool/core_selftest.dart
dart run tool/qr_check.dart
```

### 源码结构

```
lib/main.dart                 入口
lib/core/                     应用级状态、Rust FFI 加载、账号状态机、应用锁、翻译 · 8 家服务商规格与网页正文抓取、语音录制、设备身份、QR 编码与 Android 扫码、模型与版本
lib/ui/                       登录页、响应式外壳、会话列表、聊天页、贴纸搜索、应用锁、语音录制弹窗、网页翻译、图片全屏预览、设备管理、频道 Timeline、设置、翻译服务商、隐私检测、账号切换、主题、QR 视图
rust/                         telegram_core crate：自研 MTProto 2.0 协议层、账号 client 生命周期、事件轮询、config.kv、广告过滤、客户端设备身份、窗口标题
android/|windows/|linux/      三端平台壳（Kotlin MethodChannel · 原生相机扫码 / C++ / GTK runner）
assets/                       app_icon.png 与演示素材「demo_photo.jpg、demo_sticker.png、demo_voice.wav」
test/                         Dart 单元测试
tool/                         自检脚本、Linux 打包脚本 package_deb.sh、Windows 安装脚本 windows_setup.iss
```

### 发版前 README 检查

每次发版前必须检查 README 中以下内容是否受本次改动影响，受影响必须在同一版本更新，并列为发版硬性验收项：

- 平台范围、运行要求与系统集成描述；
- 下载资产名称、适用平台与安装包命名；
- 功能状态「已实现 / 占位 / 未开始」描述是否与代码一致；
- 自研 MTProto 接口与网络连接说明；
- 数据目录、构建依赖与常用命令；
- 仓库链接、文件路径、资产名与命令是否有效；
- 版本日期必须等于 Asia/Shanghai 当天日期，不得晚于当天；四段版本同一天序号只能递增、不复用；日期版一天最多一版；Release 标题统一为「Nagigram <版本号>」，版本类型只通过 tag 与 GitHub Pre-release 标记区分。

未完成上述检查不得创建版本 tag 或上传 Release。

## 运行要求

| 平台 | 最低要求 | 推荐配置 |
| --- | --- | --- |
| **Windows** | Windows 10 x64 | Windows 10 \| 11 x64 |
| **Android** | Android 7.0「API 24」以上，arm64-v8a | Android 12+ |
| **Linux** | Linux x64 \| amd64，glibc 2.35 及以上，支持 `.deb` 的桌面发行版 | Ubuntu 22.04+ \| Debian 12+ \| 同类现代桌面发行版 |

Flutter 只解决 UI 与业务逻辑的跨平台；Rust 核心动态库、原生库加载路径、系统文件打开方式与窗口标题这类能力逐平台实现，因此上表按「实际可用」而非「能不能编译」标注。

## 开源引用

- [Flutter](https://flutter.dev) - Google 推出的跨平台 UI 框架
- [Rust](https://www.rust-lang.org) - 系统级语言，负责核心调度、配置、广告过滤与窗口集成
- [Inno Setup](https://jrsoftware.org/isinfo.php) 7 - Windows 安装包制作

## 免责声明

1. **用途限制**：本项目仅供技术研究学习及交流使用，严禁用于任何商业用途或非法牟利行为。
2. **商标与版权**：文中提及的第三方产品、服务名称及商标，其商标权与著作权均归其合法所有者所有；Telegram 是 Telegram FZ-LLC 的商标。
3. **非官方声明**：本项目与 Telegram 官方及 Turrit 均无隶属或合作关系，不代表官方立场。

## 开源许可

本项目基于 [GPL-3.0](LICENSE) 许可证开源。Copyright © 2026 Rinagi.


