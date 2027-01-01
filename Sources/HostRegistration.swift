import UIKit
import SwiftUI

// 果多插件入口：果多整套界面（HGRootView）原样做成 LiveContainer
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
    static let title = "果多"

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
        // 不提供图标：传 nil 让容器自己自动渲染图标（用户要试另一个容器的效果；
        // LC 里桌面图标变默认占位是预期结果）
        let iconData: NSData? = nil
        typealias RegisterFunction = @convention(c) (
            AnyClass, Selector, NSString, NSString, NSData?, AnyObject) -> Void
        let implementation = helper.method(for: selector)
        let function = unsafeBitCast(implementation, to: RegisterFunction.self)
        function(helper, selector,
                 pageID as NSString,
                 title as NSString,
                 iconData,
                 builder as AnyObject)
        NSLog("[JuDuo] 已注册桌面页（果多，%@）", pageID)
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
        NSLog("[JuDuo] 已注册 tab 入口（果多，%@）", pageID)
    }

    // 设置页入口：插件管理页里点插件行进入果多原设置页
    // （外观/播放/弹幕/菜单手势/存储/电视/通知/关于，功能都在）。
    private static func registerSettingsPage() {
        guard let helper = NSClassFromString("LCUITweakHelper") else { return }
        let selector = NSSelectorFromString("registerSettingsPage:")
        guard helper.responds(to: selector) else { return }
        let builder: @convention(block) () -> UIViewController = {
            MainActor.assumeIsolated { HGPluginBootstrap.runOnce() }
            let controller = JuDuoSettingsHostingController(rootView: JuDuoSettingsView())
            controller.title = "设置"
            // 返回自带 UINavigationController：支持插件导航栈的容器
            // （自制容器）据此启用系统右滑返回，根页由宿主栈接管
            // 滑回插件管理；官方 LC 不支持时内层栈照常可滑。
            // 本层栏藏掉，标题/返回仍走宿主栏一条（见下）。
            let nav = UINavigationController(rootViewController: controller)
            nav.setNavigationBarHidden(true, animated: false)
            nav.title = "设置"
            return nav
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
///
/// 导航是真实内部栈：builder 返回 UINavigationController 包着本页，
/// 内层 NavigationStack 一级/二级真实推栈，二级系统右滑回一级；
/// 一级右滑回插件管理靠支持插件导航栈的容器接管（自制容器），
/// 官方 LC 不支持时一级用左上角返回按钮，属预期。可见导航栏只留
/// 内层一条（标题与返回同一行、单返回按钮），宿主栏在设置期间藏掉、
/// 离开恢复，避免双栏双返回。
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
            .navigationBarTitleDisplayMode(.inline)
            // 一级页左上角返回：退回插件管理（二级页用系统返回键，不叠加）
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        JuDuoSettingsHostingController.popToHost()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel("返回")
                }
            }
        }
        .tint(HGTheme.accent)
        .preferredColorScheme(HGAppearance(rawValue: appearance) == .system ? nil
                              : (HGAppearance(rawValue: appearance) == .light ? .light : .dark))
        .onAppear { HGPluginBootstrap.runOnce() }
        .task { signedIn = (try? await HGAPI.accountStatus())?.signedIn == true }
    }
}

/// 设置页容器：只做三件事——设置期间藏宿主导航栏（只留内层一条栏）、
/// 分层放行右滑手势（二级内层栈滑回一级，一级宿主栈滑回插件管理，
/// 防二级时宿主手势整页跳出）、离开时恢复宿主栏与手势。
/// 不再接管宿主栏标题/按钮，不再禁用内层侧滑。
final class JuDuoSettingsHostingController: UIHostingController<JuDuoSettingsView> {
    private static weak var current: JuDuoSettingsHostingController?
    private var innerObservation: NSKeyValueObservation?
    private weak var observedInner: UINavigationController?
    private var leaving = false

    /// builder 返回的自带导航控制器
    private var pluginNav: UINavigationController? { navigationController }
    /// 宿主栈（插件管理所在）：自带栈被宿主推入时是它的上一层
    private var hostNav: UINavigationController? {
        pluginNav?.navigationController ?? pluginNav
    }

    static func popToHost() { current?.popToHost() }

    private func popToHost() {
        if let host = hostNav, host.viewControllers.count > 1 {
            host.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        leaving = false
        Self.current = self
        syncNavigation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Self.current = self
        observeInner()
        syncNavigation()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncNavigation()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 真退出设置（宿主栈里已没有自带栈）才恢复宿主栏；
        // 弹 sheet / 被覆盖时不恢复，免得栏闪烁。
        let host = hostNav
        let stillInStack = (host === pluginNav)
            || (pluginNav.map { host?.viewControllers.contains($0) ?? false } ?? false)
        if !stillInStack || isMovingFromParent || isBeingDismissed {
            leaving = true
            restoreHost()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if leaving {
            restoreHost()
            if Self.current === self { Self.current = nil }
        }
    }

    private func restoreHost() {
        if let host = hostNav, host !== pluginNav {
            host.setNavigationBarHidden(false, animated: false)
        }
        hostNav?.interactivePopGestureRecognizer?.isEnabled = true
    }

    /// 设置内层 NavigationStack 对应的导航控制器
    private var innerNavigationController: UINavigationController? {
        func walk(_ vc: UIViewController) -> UINavigationController? {
            for child in vc.children {
                if let nav = child as? UINavigationController { return nav }
                if let found = walk(child) { return found }
            }
            return nil
        }
        return walk(self)
    }

    private func observeInner() {
        guard let inner = innerNavigationController, observedInner !== inner else { return }
        observedInner = inner
        innerObservation = inner.observe(\.viewControllers, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncNavigation() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.syncNavigation() }
        }
    }

    private func syncNavigation() {
        guard !leaving else { return }
        // 自带栈的栏藏掉（容器据它启用右滑，栏面走内层栈一条）
        if let pluginNav, !pluginNav.isNavigationBarHidden {
            pluginNav.setNavigationBarHidden(true, animated: false)
        }
        // 宿主栏藏掉，避免与内层栏双栏双标题；离开时 restoreHost 还原
        if let host = hostNav, host !== pluginNav, !host.isNavigationBarHidden {
            host.setNavigationBarHidden(true, animated: false)
        }
        observeInner()
        guard let inner = innerNavigationController else { return }
        if inner.isNavigationBarHidden {
            inner.setNavigationBarHidden(false, animated: false)
        }
        // 分层右滑：内层手势常开（二级滑回一级）；
        // 宿主手势只在一级放行（滑回插件管理），二级时关掉防整页跳出。
        if inner.interactivePopGestureRecognizer?.isEnabled != true {
            inner.interactivePopGestureRecognizer?.isEnabled = true
        }
        let depth = inner.viewControllers.count
        if let host = hostNav, host !== pluginNav {
            let shouldEnable = depth <= 1
            if host.interactivePopGestureRecognizer?.isEnabled != shouldEnable {
                host.interactivePopGestureRecognizer?.isEnabled = shouldEnable
            }
        }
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        hideInnerTabBar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hideInnerTabBar()
    }

    /// 果多根视图自带 TabView（发现/推荐/搜索/我的），导航靠右侧胶囊，
    /// 内层标签栏必须藏掉；宿主 LC 的 tab 栏不在本 VC 子树里，不受影响，
    /// 由根视图的 toolbarVisibility 控制显隐（普通页显示、推荐/播放隐藏）。
    private func hideInnerTabBar() {
        func walk(_ vc: UIViewController) {
            for child in vc.children {
                if let tab = child as? UITabBarController, !tab.tabBar.isHidden {
                    tab.tabBar.isHidden = true
                }
                walk(child)
            }
        }
        walk(self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 宿主若是 SwiftUI 导航栈，appear 后可能把栏重新亮出来，再压一次
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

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
