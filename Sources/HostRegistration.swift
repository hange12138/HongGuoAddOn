import UIKit
import SwiftUI

// 剧多插件入口：果多整套界面（HGRootView）原样做成 LiveContainer
// UIAddOn 插件。运行时按类名查找 LCUITweakHelper，constructor 里
// 注册一次，只注册不初始化；旧宿主没有对应方法就静默跳过。
//
// 三个入口：
//   桌面整页 registerAddOnPageWithID:title:iconData:builder:
//     pageID "com.hongguo.addon" 稳定不变（桌面图标位置按它存）
//   官方 LC 底部 tab registerTabBarItem:...
//   插件管理设置页 registerSettingsPage:（果多原设置页 HGMineSettings）
//
// 方向：宿主容器 VC 把 supportedInterfaceOrientations 转发给插件
// VC，方向政策由插件 VC 声明（见 JuDuoHostingController），
// 果多 HGOrientation 的冻结/手动锁定逻辑在此生效。
enum HostRegistration {
    static let pageID = "com.hongguo.addon"
    static let title = "剧多"

    static func register() {
        registerAddOnPage()
        registerTab()
        registerSettingsPage()
    }

    static func makeRootViewController() -> UIViewController {
        MainActor.assumeIsolated { HGPluginBootstrap.runOnce() }
        let controller = JuDuoHostingController(rootView: HGRootView())
        controller.title = title
        return controller
    }

    private static func registerAddOnPage() {
        guard let helper = NSClassFromString("LCUITweakHelper") else { return }
        let selector = NSSelectorFromString(
            "registerAddOnPageWithID:title:iconData:builder:")
        guard helper.responds(to: selector) else {
            NSLog("[JuDuo] 宿主暂无统一插件页接口，先走设置页入口")
            return
        }
        let builder: @convention(block) () -> UIViewController = {
            makeRootViewController()
        }
        // 图标用内嵌 PNG 数据（纯 Foundation 解码）：constructor 在
        // UIKit 建立前执行，现场绘图会闪退，见 Icon.swift。
        let iconData = HongGuoIcon.pngData as NSData?
        typealias RegisterFunction = @convention(c) (
            AnyClass, Selector, NSString, NSString, NSData?, AnyObject) -> Void
        let implementation = helper.method(for: selector)
        let function = unsafeBitCast(implementation, to: RegisterFunction.self)
        function(helper, selector,
                 pageID as NSString,
                 title as NSString,
                 iconData,
                 builder as AnyObject)
        NSLog("[JuDuo] 已注册桌面页（剧多，%@）", pageID)
    }

    private static func registerTab() {
        guard let helper = NSClassFromString("LCUITweakHelper") else { return }
        let selector = NSSelectorFromString(
            "registerTabBarItem:tag:tabBarText:tabBarSystemImage:")
        guard helper.responds(to: selector) else { return }
        let builder: @convention(block) () -> UIViewController = {
            makeRootViewController()
        }
        typealias RegisterFunction = @convention(c) (
            AnyClass, Selector, AnyObject, NSString, NSString, NSString) -> Void
        let implementation = helper.method(for: selector)
        let function = unsafeBitCast(implementation, to: RegisterFunction.self)
        function(helper, selector,
                 builder as AnyObject,
                 pageID as NSString,
                 title as NSString,
                 "play.rectangle.fill" as NSString)
        NSLog("[JuDuo] 已注册 tab 入口（剧多，%@）", pageID)
    }

    // 设置页入口：插件管理页里点插件行进入果多原设置页
    // （外观/播放/弹幕/菜单手势/存储/电视/通知/关于，功能都在）。
    private static func registerSettingsPage() {
        guard let helper = NSClassFromString("LCUITweakHelper") else { return }
        let selector = NSSelectorFromString("registerSettingsPage:")
        guard helper.responds(to: selector) else { return }
        let builder: @convention(block) () -> UIViewController = {
            MainActor.assumeIsolated { HGPluginBootstrap.runOnce() }
            let controller = UIHostingController(rootView: JuDuoSettingsView())
            controller.title = "剧多设置"
            return controller
        }
        typealias RegisterFunction = @convention(c) (AnyClass, Selector, AnyObject) -> Void
        let implementation = helper.method(for: selector)
        let function = unsafeBitCast(implementation, to: RegisterFunction.self)
        function(helper, selector, builder as AnyObject)
        NSLog("[JuDuo] 已注册设置页入口")
    }
}

/// 插件管理里的设置页：果多 HGMineSettings 原样，登录态现查，
/// 退出登录走果多原逻辑（切回游客库 + HGAPI.logout）。
struct JuDuoSettingsView: View {
    @State private var signedIn = false
    @AppStorage(HGAppearance.key) private var appearance = HGAppearance.dark.rawValue

    var body: some View {
        NavigationStack {
            HGMineSettings(signedIn: signedIn, onLogout: {
                Task {
                    HGLibrary.shared.switchAccount(nil)
                    signedIn = false
                    try? await HGAPI.logout()
                }
            })
        }
        .tint(HGTheme.accent)
        .preferredColorScheme(HGAppearance(rawValue: appearance) == .system ? nil
                              : (HGAppearance(rawValue: appearance) == .light ? .light : .dark))
        .onAppear { HGPluginBootstrap.runOnce() }
        .task { signedIn = (try? await HGAPI.accountStatus())?.signedIn == true }
    }
}

/// 根页面容器：方向政策由本 VC 声明，宿主容器转发过来。
/// 果多原逻辑（HGAppDelegate.supportedInterfaceOrientations）：
/// 触控板冻结 > 播放页手动锁定 > 横竖都跟系统转（除倒置）。
final class JuDuoHostingController: UIHostingController<HGRootView> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if let frozen = HGOrientation.frozenMask { return frozen }
        if let manual = HGOrientation.manualMask { return manual }
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return [.portrait, .landscapeLeft, .landscapeRight]
    }

    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 插件内弹播放页/设置/扫码时 presentedViewController 非空，不停；
        // 回 LiveContainer 桌面、切宿主 tab、整页被推出时暂停并存进度。
        // 听书模式开启时 HGPlaybackSession.pauseAllForPluginExit 内部放行。
        if presentedViewController == nil {
            HGPlaybackSession.pauseAllForPluginExit()
        }
    }
}

/// constructor 入口（Entry.m 调用）。只注册，不预加载 JS 核心、
/// 不发网络请求；核心在第一次打开页面时才初始化。
@_cdecl("HongGuoAddOnRegister")
public func hongGuoAddOnRegister() {
    HostRegistration.register()
}
