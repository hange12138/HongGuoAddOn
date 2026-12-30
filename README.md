# HongGuoAddOn（红果插件）

仅供个人学习使用；内容来自红果/西饭/河马各平台接口，取源核心源自
GuoDuo（果多，GPL-3.0，见下「许可证与交付说明」与 NOTICE）。
界面功能与设置以果多为参照逐步对齐（分阶段施工中）。

LiveContainer UIAddOns framework 插件：首页（红果频道 + 西饭/河马
分区 + 题材筛选 + 海报网格）、上滑刷剧、三片源搜索（红果/西饭/
河马）、剧集列表（西饭/河马付费集锁定明示、不可播）、点播（竖滑
切集跳过锁定集 + 下一集预加载 + 控件自动隐藏）、横屏全屏、本地
续播、弹幕、评论（只看；弹幕/评论只有红果有，非红果隐藏入口）、
插件管理内的设置页（外观/弹幕/播放/数据：默认清晰度与倍速、铺满
全屏、自动沉浸、听书模式、锁屏/灵动岛播放卡片开关等）。播放页可
临时切清晰度/倍速；锁屏卡片走系统 Now Playing（插件无 widget
extension，不是 Live Activity）。
浮层 UI：静态小面积用系统材质玻璃（ultraThinMaterial + 高光描边），
播放控件盖在视频上用半透明深色不做实时模糊，省电为主。
背景跟随系统深浅色。**无登录**、无电视联动、不连作者服务器。

状态：已编译成功并在官方 LiveContainer 真机跑通（tab 入口）；
personal 容器桌面图标入口与新版手势/首页待真机验收。

## 取源路线（为什么不用 Rust 静态库）

只用 GuoDuo 的 JS 核心 `hgcore.js`（JavaScriptCore 运行），Swift 侧
自己写宿主桥（Native 网络/加密/定时器/kv）+ 调用层。`hgcore.js`
本身就是多平台核心：红果/西饭/河马的浏览、搜索、详情、免费集
播放全在 JS 内（`browse` 传 category、`search` 传 source、其余靠
`xifan:`/`hema:` 编号前缀路由）。已封装 `browse` / `search` /
`resolveShare` / `rank` / `find` / `suggest` / `episodes` /
`source` / `stats` / `seriesInfo` / `seasons` / `reviews` /
`danmaku` / `comments`，全部匿名，不调任何 `account*` 登录接口
（登录为后续阶段）。西饭/河马无弹幕/评论/登录、付费集锁定无法
解锁，是果多本身的上限。

不带 Rust 静态库 `liblvguo_core.a`（14MB）的依据（读 GuoDuo 源码核实）：

- GuoDuo 自己的播放链就是「Rust 核心优先、JS 核心兜底」：
  `HGAPI.source()` 先走 LVCore，失败退回 `jsSource()`；DEBUG 还有
  `HG_SKIP_LVCORE=1` 专门自测 JS 备用核心。JS-only 是它设计内
  的完整链路，不是残缺路线。
- JS `source()` 内部三条匿名路线：single（匿名设备注册 + 签名）、
  App 播放接口、官网公开兜底（360P H.264 未加密）。无登录可跑；
  弹幕/评论走匿名设备身份 + 评论签名，同样不需要登录
  （评论新接口注释明确写了「匿名设备 + 评论签名就能拿到列表」）。
- Rust 核心在 GuoDuo 里的不可替代点是本地解密流（127.0.0.1 边下
  边解）和全集详情；这两件 JS 链都有对应物：剧集列表 JS 走 App
  详情接口拿全集，加密流本插件自己写了 CENC 整集解密
  （`Sources/CencDecryptor.swift`）。

代价（薄版接受）：加密片源要**整集下载完再播**（短剧一集 1~3 分钟，
720P 约几 MB 到几十 MB，界面有下载进度；播过的集进本地缓存，
二次打开秒开）。边下边播（AVAssetResourceLoader + Range 现解）
留作第二期。画质默认挑最接近 720P 的档；有未加密 ≥480P 档时
直接流播秒开。

体积估计：Swift 源码编译后约 1~2MB + `hgcore.js` 324KB + 图标，
framework 总计 **约 1.5~2.5MB**（带 Rust 库则 +14MB 且要处理
本地 HTTP 服务的挂起/复活，薄版不值）。

## 许可证与交付说明

- 本插件以 **GPL-3.0** 发布，许可证全文见仓库根目录 `LICENSE`。
- 本目录 Swift/ObjC 代码为自写，借 GuoDuo 的机制与接口形状
  （HG.* 方法签名、Native 桥约定、数据字段）；后续阶段按果多对齐
  界面功能时会移植其 GPL-3.0 源码，保留署名（见 NOTICE）。
- `hgcore.js` 来自 GuoDuo（https://github.com/81199000/GuoDuo，
  路径 `HongGuo/Resources/hgcore.js`），**GPL-3.0**。本仓库公开源码，
  但 `hgcore.js` **不进仓库**（`.gitignore` 已忽略）：版本钉在
  `Resources/hgcore.pin`（commit + SHA-256），`build.sh` 构建时
  按钉版本自动取并校验（本地已有且哈希相符则不联网），不提交。
  带 hgcore.js 的 framework 产物只作 Actions artifact 下载，
  不提交进公开仓库；分发该 framework 时整个插件按 GPL-3.0
  提供源码（即本仓库）。
- 图标自备：512x512 PNG（红底 + 白果 + 播放三角）以 base64 内嵌在
  `Sources/Icon.swift`，`Resources/icon.png` 是同一张图，不含第三方素材。
  注册在 constructor 里、UIKit 建立前执行，只许 Foundation 解码内嵌
  数据，禁止现场绘图（真机闪退即此因）。

## 构建

需要 macOS + Xcode（iPhoneOS SDK）。部署目标 **iOS 18.4**
（与 GuoDuo 一致，后续移植其 SwiftUI 代码不用降级改 API）。

```bash
# 构建（swiftc + clang 直接组装 framework，无需 Xcode 工程；
# hgcore.js 按 Resources/hgcore.pin 自动取并校验）
./build.sh
# 产物：build/HongGuoAddOn.framework（未签名/ad-hoc，宿主导入时重签）
```

GitHub Actions（`.github/workflows/build.yml`）推送到 main 自动
构建：hgcore.js 按钉版本取并校验，framework zip 只上传 artifact
（`HongGuoAddOn-framework`），`dist/` 只回提交构建状态与日志。

## 导入与入口

1. 宿主 **设置 → 插件管理 → 右上角 +**，选择 `HongGuoAddOn.framework`；
2. 重启宿主（UIAddOns 在启动时 dlopen，导入/启停后都要重启才生效）；
3. 入口按宿主分：
   - **personal 容器桌面图标「红果」**：走宿主统一插件接口注册
     （见下节），插件与总开关都开着时图标在桌面，点开整页；
     同插件的 tab 注册被整页去重，不会多出底部 tab；
   - **官方 LiveContainer 底部 tab「红果」**：官方没有整页接口，
     插件改注册官方的 `registerTabBarItem:`，以 tab 形式呈现；
   - **兜底**：设置 → 插件管理 → 点 HongGuoAddOn 行
     （`registerSettingsPage:`，旧宿主没有统一接口时靠它）。

## 宿主统一插件接口（红果为第一个样例）

宿主给所有 UIAddOns 插件的公开接口在
`Utilities/LCUITweakHelper.h`，插件不链接宿主、运行时按类名
查找 `LCUITweakHelper` 调用，不依赖任何宿主私有符号。
后续插件照此接入即可，红果的实现见
`Sources/HostRegistration.swift`。

```objc
// 桌面整页（伪内置页）：constructor 里调用一次
+ (void)registerAddOnPageWithID:(NSString *)pageID
                          title:(NSString *)title
                       iconData:(nullable NSData *)iconData
                        builder:(LCUISettingsPageBuilder)builder;
// pageID:   稳定 id，跨版本不变，桌面图标位置按它保存；
//           同 id 首个注册胜出，后注册的被拒绝（防抢图标/位置）
// title:    图标下与切换器卡片上的名字
// iconData: PNG 方形 ≥180x180；nil = 通用拼图块
// builder:  UIViewController * (^)(void)，首次打开时调用一次；
//           返回的 VC 在多次打开间被宿主保留（同设置/应用源），
//           划卡关闭或插件关闭后丢弃，下次打开重新构建

// 设置页入口（插件管理页点行进入），同样 constructor 调用一次
+ (void)registerSettingsPage:(LCUISettingsPageBuilder)builder;
```

接入约定（样例做法）：

- **只注册、不初始化**：constructor 里只调上面两个注册方法；
  重活（本插件的 JS 核心、网络）等 builder 首次被调用、
  页面打开时再懒加载，不拖慢宿主启动。
- **id 用反域名且永不改**：红果 `com.hongguo.addon`
  （与 framework 的 CFBundleIdentifier 一致）；改 id 等于
  换一个图标位置。
- **图标自备 PNG 数据**：红果内嵌 512x512 PNG 的 base64，注册时
  Foundation 解码传入（`Sources/Icon.swift`），不依赖 bundle 资源路径、
  不在 constructor 里绘图。
- **页面生命周期归插件**：VC 被宿主保留期间，边缘回桌面再
  重开是同一个 VC。插件须在 `viewWillDisappear`（SwiftUI
  `onDisappear`）收尾（红果：停播放、存进度、释放音频会话），
  重开时在原地恢复（红果播放页原集原进度重新加载，缓存秒开）；
  划卡后 VC 被丢弃，下次 builder 重新构建。
- **方向政策由插件 VC 声明**：宿主容器 VC 转发
  `supportedInterfaceOrientations` 等给插件 VC；宿主
  Info.plist 已含横竖屏与后台音频。红果根 VC 默认
  `.allButUpsideDown`，播放器全屏时切 `.landscape`
  并 `requestGeometryUpdate` 请求横屏。
- **数据隔离**：插件自己的 UserDefaults/文件加专属前缀
  （红果 `hongguo.addon.`），不碰宿主与其他插件的数据。
- **旧宿主兼容**：调用前 `respondsToSelector:` 探活，
  没有统一接口就静默降级到设置页入口，不崩宿主。

## 数据隔离与收尾

- UserDefaults 键、文件目录全部 `hongguo.addon.` 前缀
  （`Sources/Store.swift`）；JS 核心的匿名设备身份经 kv 桥落到
  `hongguo.addon.kv.*`，不写钥匙串、不碰宿主数据。
- 解密缓存：Application Support/`hongguo.addon/episodes/`，
  上限 30 集/约 800MB 自动淘汰最旧。
- 页面消失（边缘回桌面）/划卡：停播放器、存续播进度、取消下载
  与取源任务、释放音频会话（`notifyOthersOnDeactivation`）；
  VC 被宿主保留时重开原地恢复播放，划卡丢弃后靠续播记录恢复。
- 不连作者服务器：无更新检查、无 JS 热更新、无反馈上报；
  网络只连红果接口与片源 CDN（JS 核心内部）。

## 文件清单

```
HongGuoAddOn/
├── README.md                  本文件
├── build.sh                   构建脚本（产出 .framework）
├── HongGuoAddOn-Info.plist    framework Info.plist
├── HongGuoAddOn.h             公共头占位
├── Resources/
│   ├── hgcore.README.md       hgcore.js 放置说明（文件本身不交付）
│   └── icon.png               自备图标（静态导出）
└── Sources/
    ├── Entry.m                constructor，只注册不初始化
    ├── HostRegistration.swift 统一插件接口注册（桌面页 + 设置页兜底）
    ├── JSCoreBridge.swift     JSContext 宿主 + Native 桥 + HG.* 调用层
    ├── NativeCrypto.swift     随机/摘要/AES/gzip 原语
    ├── Models.swift           数据模型（字段对齐 HG.* 返回）
    ├── Store.swift            前缀隔离存储 + 续播记录
    ├── CencDecryptor.swift    CENC 整集解密（自写）
    ├── EpisodePreparer.swift  选档/下载/解密/缓存
    ├── Icon.swift             图标 PNG 内嵌数据
    └── Views/
        ├── HomeView.swift     发现/分类/搜索/继续观看
        ├── DetailView.swift   剧集列表/继续观看
        ├── PlayerView.swift   播放器/上下集/横屏/续播/收尾
        ├── DanmakuOverlay.swift 弹幕层
        └── CommentsView.swift 评论（只看，分页）
```

## 未验证项（如实）

- 未编译：Swift 语法与 API 只做了人工自洽检查，首次构建可能有小错。
- hgcore.js 在本插件桥下能否完整跑通（尤其设备注册、签名、取源
  三条路线的实际成功率）未经真机验证；桥的语义按 GuoDuo 源码对照写。
- CENC 解密未经真实片源验证（盒子结构按 ISO-BMFF 与上游行为对照，
  子样本加密格式会明确报错而不是花屏）。
- 横屏全屏：方向由插件 VC 声明、宿主容器转发（接口已定），
  但 `requestGeometryUpdate` 在宿主整页容器里的实际效果
  未经真机验证；不生效时退回竖屏看，不报错。
- 桌面图标/卡片保留/划卡丢弃的宿主行为按接口头文件注释
  理解，未经真机验证（验收步骤 3、9、10 覆盖）。
- 弹幕量受服务端按匿名设备分档影响，可能偏少；评论匿名能拿到
  多少以服务端为准。

## 真机验收步骤

1. 放 `hgcore.js` → `./build.sh` 成功产出 framework；
2. 设置 → 插件管理 → + 导入 → 重启宿主；
3. 桌面出现「红果」图标（或先从插件管理点行进入）→ 打开是发现列表，
   热播/真人/漫剧/AI 四个分类能切换、下拉刷新、滚动加载更多；
4. 搜索一部剧 → 有结果 → 进详情 → 剧集列表集数完整；
5. 点一集 → 取源/下载进度 → 开始播放，有声有画；
6. 弹幕出现（可开关）、点评论按钮能看本集评论并翻页；
7. 上滑下一集、下滑上一集、上下集按钮可用，播完自动下一集；
8. 全屏按钮 → 横屏播放 → 退出回竖屏；
9. 播到一半边缘手势回桌面 → 声音立刻停；从卡片/图标重开 →
   继续观看进同一集同一进度附近续播；
10. 划卡关闭后重开宿主，插件仍在、记录还在；关掉插件开关重启，
    桌面图标/入口消失且宿主无异常。
