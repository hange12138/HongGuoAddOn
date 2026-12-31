# 果多（HongGuoAddOn）

作者：N。仅供个人学习使用。

果多（GuoDuo）界面与功能的 LiveContainer UIAddOn 插件版：所有页面
跟果多保持一样——主页（三套主题：专辑 / 奈飞 / 红果）、推荐刷剧、
搜索（红果 / 西饭 / 河马三平台）、详情选集、播放页（竖滑切集、
手势、弹幕、评论、清晰度、环境光、听书、画中画）、我的（登录、
历史、收藏、点赞、预约）、电视联动。只是形态从独立 App 变成
LiveContainer 插件，framework 名与仓库名保持 HongGuoAddOn。

设置在 LiveContainer 设置 → 插件管理 → 点「果多」进入，就是果多
原设置页（外观 / 播放与沉浸 / 弹幕 / 菜单与手势 / 存储 / 电视 /
通知 / 关于），设置项功能都在。软件设置只在插件管理里，
播放页右上角三点是播放相关菜单。

## 与果多 App 的差异（插件形态限制）

- **无 Rust 核心**：不带 `liblvguo_core.a`，取源走 JS 核心链
  （果多设计内的兜底路线），加密片源边下边解。
- **热更新、问题反馈已去掉**，不连果多作者服务器；通知保留，
  数据源是本仓库 `Notices/notices.json`，发通知改这个文件。
- **壁纸广场已去掉，电视应用目录停用**（依赖原作者服务器）；遥控器、
  接播、投屏、扫码登录电视保留。LiveContainer 宿主 Bonjour
  声明里没有 `_guoduo._tcp`，电视自动发现可能受限，可手动填地址。
- 登录态钥匙串 service 为 `com.hongguo.addon.core`；数据文件收在
  宿主沙盒的 `com.hongguo.addon` 子目录，不碰宿主其他数据。
- 西饭 / 河马无弹幕、评论、登录，付费集锁定无法解锁（果多本身上限）。

## 构建

GitHub Actions（macos-26-intel 池）推送 main 自动构建，产物
`HongGuoAddOn-framework` 只作 Actions artifact 下载。本地构建：

```
./build.sh   # 产出 build/HongGuoAddOn.framework
```

二进制资源（hgcore.js、字体、Logo）不进仓库，构建时按
`Resources/hgcore.pin` 钉住的 GuoDuo commit 现取，hgcore.js
校验 SHA-256。果多更新接口时，改 pin 的 commit + sha256 并同步
`Sources/GuoDuo/` 相关源码即可。

## 导入

LiveContainer 设置 → 插件管理 → 右上角 +，选择 Actions
artifact 解压出的 `HongGuoAddOn.framework`，重启宿主。桌面出现「果多」图标
（官方 LiveContainer 为底部 tab），插件管理里点行进设置。

## 许可证

GPL-3.0，见 LICENSE 与 NOTICE。界面与功能源码整套移植自
GuoDuo（https://github.com/81199000/GuoDuo ，GPL-3.0）。
与红果短剧 / 字节跳动、西饭、河马及任何内容方没有任何隶属、
合作或授权关系，不存储、不提供任何视频内容，片源均来自各
平台接口。仅供个人学习使用。

构建：GitHub Actions（macos-26-intel），产物见 Actions artifact。
