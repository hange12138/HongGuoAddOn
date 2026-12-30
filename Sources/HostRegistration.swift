import UIKit
import SwiftUI

// 宿主统一插件接口的第一个样例（红果只用公开接口，不依赖宿主私有符号）：
// 运行时按类名查找 LCUITweakHelper，constructor 里注册一次。
// 旧宿主没有对应方法就静默跳过，至少能从设置页打开。
//
// 公开接口（Utilities/LCUITweakHelper.h）：
//   +[LCUITweakHelper registerAddOnPageWithID:title:iconData:builder:]
//     pageID:   NSString  稳定 id，跨版本不变（桌面图标位置按它存），
//                         本插件 "com.hongguo.addon"；同 id 首个注册胜出
//     title:    NSString  图标下/卡片上的名字，本插件 "红果"
//     iconData: NSData?   PNG 方形 ≥180x180，nil = 通用拼图块
//     builder:  UIViewController * (^)(void)
//                         首次打开时调用一次，返回的 VC 在多次打开间
//                         被宿主保留（同设置/应用源），划卡关闭或插件
//                         关闭后丢弃，下次打开重新构建
//   +[LCUITweakHelper registerSettingsPage:]  设置页入口（兜底）
//   +[LCUITweakHelper registerTabBarItem:tag:tabBarText:tabBarSystemImage:]
//     官方 LiveContainer 的底部 tab 入口（官方没有整页接口，靠它呈现）；
//     personal 容器里同插件整页+tab 去重、整页胜出，仍是桌面图标。
//
// 方向：宿主容器 VC 把 supportedInterfaceOrientations 等转发给插件
// VC，方向政策由插件 VC 自己声明（见 HongGuoHostingController）；
// 宿主 Info.plist 已含横竖屏与后台音频，插件无需也不能改。
enum HostRegistration {
    static let pageID = "com.hongguo.addon"
    static let title = "红果"

    /// constructor 时调用一次。只做运行时查找 + 注册；builder 在用户
    /// 首次打开页面时才执行，注册本身不初始化 JS 核心、不发请求。
    static func register() {
        registerAddOnPage()
        registerTab()
        registerSettingsPage()
    }

    static func makeRootViewController() -> UIViewController {
        let controller = HongGuoHostingController(rootView: HongGuoRootView())
        controller.title = title
        return controller
    }

    // 桌面整页（伪内置页）：图标打开、整页呈现、切换器卡片由宿主负责，
    // 页面内容归插件。VC 被宿主保留期间，播放页靠 viewWillDisappear
    // （SwiftUI onDisappear）停播放存进度，重开时在原地恢复。
    private static func registerAddOnPage() {
        guard let helper = NSClassFromString("LCUITweakHelper") else { return }
        let selector = NSSelectorFromString(
            "registerAddOnPageWithID:title:iconData:builder:")
        guard helper.responds(to: selector) else {
            NSLog("[HongGuoAddOn] 宿主暂无统一插件页接口，先走设置页入口")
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
        NSLog("[HongGuoAddOn] 已注册桌面页（红果，%@）", pageID)
    }

    // 官方 LC 的底部 tab 入口：官方没有 registerAddOnPage（探活跳过），
    // tab 是它唯一的整页呈现。personal 容器同插件整页+tab 去重、整页
    // 胜出，不会多出 tab。constructor 路径只传字符串和 block，零 UIKit。
    // tag 避开官方保留的 apps/settings/tweaks/sources，用插件 id。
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
        NSLog("[HongGuoAddOn] 已注册 tab 入口（红果，%@）", pageID)
    }

    // 设置页入口：宿主按 framework 文件名派生 identifier
    // （external.HongGuoAddOn.framework），插件管理页里点插件行进入
    // 插件自己的设置页（外观/弹幕/播放/数据/关于），不再给根页面。
    private static func registerSettingsPage() {
        guard let helper = NSClassFromString("LCUITweakHelper") else { return }
        let selector = NSSelectorFromString("registerSettingsPage:")
        guard helper.responds(to: selector) else { return }
        let builder: @convention(block) () -> UIViewController = {
            let controller = UIHostingController(rootView: SettingsView())
            controller.title = "红果设置"
            return controller
        }
        typealias RegisterFunction = @convention(c) (AnyClass, Selector, AnyObject) -> Void
        let implementation = helper.method(for: selector)
        let function = unsafeBitCast(implementation, to: RegisterFunction.self)
        function(helper, selector, builder as AnyObject)
        NSLog("[HongGuoAddOn] 已注册设置页入口")
    }
}

/// 根页面容器：方向政策由本 VC 声明，宿主容器转发过来。
/// 默认竖屏为主（可转横屏），播放器全屏时只许横屏。
final class HongGuoHostingController: UIHostingController<HongGuoRootView> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        OrientationGate.shared.landscapeOnly ? .landscape : .allButUpsideDown
    }

    override var shouldAutorotate: Bool { true }
}

/// 播放器横屏开关（单例，播放页进入全屏时打开、退出/消失时关掉）。
final class OrientationGate {
    static let shared = OrientationGate()
    private init() {}

    var landscapeOnly = false {
        didSet {
            DispatchQueue.main.async {
                guard let scene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive })
                    ?? UIApplication.shared.connectedScenes
                        .compactMap({ $0 as? UIWindowScene }).first else { return }
                scene.keyWindow?.rootViewController?
                    .setNeedsUpdateOfSupportedInterfaceOrientations()
                let mask: UIInterfaceOrientationMask = self.landscapeOnly
                    ? .landscapeRight : .portrait
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                    NSLog("[HongGuoAddOn] 方向切换未生效: %@", error.localizedDescription)
                }
            }
        }
    }
}

/// constructor 入口（Entry.m 调用）。只注册，不预加载 JS 核心、
/// 不发网络请求；核心在第一次打开页面时才初始化。
@_cdecl("HongGuoAddOnRegister")
public func hongGuoAddOnRegister() {
    HostRegistration.register()
}
