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
            let controller = JuDuoSettingsHostingController(rootView: JuDuoSettingsView())
            controller.title = "设置"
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
///
/// 导航只留宿主 LC 一条栏：设置自带 NavigationStack（二级页靠它推），
/// 内层栈的导航栏整条藏掉，宿主栏左按钮被接管成分层返回——
/// 二级页点它先退回一级设置，一级页点它才退回插件管理
/// （LC 原生返回会从二级页直接跳出到插件管理，不能留）。
/// 标题同步到宿主栏，与返回按钮同一行。见 JuDuoSettingsHostingController。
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
        }
        .tint(HGTheme.accent)
        .preferredColorScheme(HGAppearance(rawValue: appearance) == .system ? nil
                              : (HGAppearance(rawValue: appearance) == .light ? .light : .dark))
        .onAppear { HGPluginBootstrap.runOnce() }
        .task { signedIn = (try? await HGAPI.accountStatus())?.signedIn == true }
    }
}

/// 设置页容器：藏内层设置栈的导航栏，接管宿主 LC 导航栏的
/// 左按钮和标题。宿主栏里实际在栈上的是包着本 VC 的 SwiftUI
/// 宿主 VC，改它的 navigationItem；每次布局时同步（宿主 SwiftUI
/// 更新可能把按钮/标题刷回去，推二级页时深度和标题也在这里跟上）。
final class JuDuoSettingsHostingController: UIHostingController<JuDuoSettingsView> {
    private lazy var backButton = UIBarButtonItem(
        image: UIImage(systemName: "chevron.left"),
        style: .plain, target: self, action: #selector(backTapped))
    /// 宿主栈上包着本 VC 的那个 VC（appear 时记下，离开时靠它判断是否真退出）
    private weak var hostVC: UIViewController?
    /// 正在退出设置页：同步逻辑停手，别把刚恢复的宿主栏又改回去
    private var leaving = false
    /// 内层栈变化观察（推/退二级页时宿主栏深度、标题、手势立刻跟上）
    private var innerObservation: NSKeyValueObservation?
    private weak var observedInner: UINavigationController?
    /// 兜底左滑返回：内层栈的系统手势被藏栏影响时，二级页靠它退回一级
    private lazy var edgePan: UIScreenEdgePanGestureRecognizer = {
        let g = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgePanned(_:)))
        g.edges = .left
        g.delegate = self
        return g
    }()

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        leaving = false
        hostVC = navigationController?.topViewController
        syncHostBar()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hostVC = navigationController?.topViewController
        if view.gestureRecognizers?.contains(edgePan) != true { view.addGestureRecognizer(edgePan) }
        observeInner()
        syncHostBar()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncHostBar()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 真退出（宿主栈里已没有包着我们的 VC）才恢复宿主栏；
        // 弹 sheet / 被覆盖时不恢复。旧版只看 isMovingFromParent，
        // SwiftUI 导航 pop 时它常为 false，导致宿主侧滑手势一直被关着、
        // 进过二级页后返回按钮/手势失效——这是这次的根因。
        let outer = navigationController
        let stillInStack = hostVC.map { outer?.viewControllers.contains($0) ?? false } ?? false
        if !stillInStack || isMovingFromParent || isBeingDismissed {
            leaving = true
            restoreHostBar()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if leaving { restoreHostBar() }
    }

    private func restoreHostBar() {
        if let host = hostVC {
            host.navigationItem.hidesBackButton = false
            if host.navigationItem.leftBarButtonItem === backButton {
                host.navigationItem.leftBarButtonItem = nil
            }
        }
        // 宿主侧滑手势必须还回去，否则插件管理其它页面也滑不动
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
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
            DispatchQueue.main.async { self?.syncHostBar() }
            // 转场结束后标题/深度再对一次（转场中 topViewController 可能还是旧页）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.syncHostBar() }
        }
    }

    private func syncHostBar() {
        guard !leaving, let outer = navigationController else { return }
        // 宿主栏上实际在栈上的是包着本 VC 的 SwiftUI 宿主 VC
        let host = hostVC ?? outer.topViewController
        guard let host, outer.viewControllers.contains(host) else { return }
        hostVC = host
        if outer.isNavigationBarHidden { outer.setNavigationBarHidden(false, animated: false) }
        observeInner()
        let inner = innerNavigationController
        if let inner, !inner.isNavigationBarHidden {
            inner.setNavigationBarHidden(true, animated: false)
        }
        let depth = inner?.viewControllers.count ?? 1
        // 标题跟内层当前页走（一级「设置」，二级各子页标题），与返回同一行。
        // 必须写 navigationItem.title：宿主 SwiftUI 会给包着插件的 VC 写一个
        // 空的 navigationItem.title，只写 host.title 会被它盖住、栏上没标题。
        let innerTitle = [inner?.topViewController?.navigationItem.title,
                          inner?.topViewController?.title]
            .compactMap { $0 }.first { !$0.isEmpty }
        let title = innerTitle ?? (depth <= 1 ? "设置" : host.navigationItem.title ?? "设置")
        if host.title != title { host.title = title }
        if host.navigationItem.title != title { host.navigationItem.title = title }
        if host.navigationItem.titleView != nil { host.navigationItem.titleView = nil }
        if host.navigationItem.largeTitleDisplayMode != .never {
            host.navigationItem.largeTitleDisplayMode = .never
        }
        if !host.navigationItem.hidesBackButton { host.navigationItem.hidesBackButton = true }
        if host.navigationItem.leftBarButtonItem !== backButton {
            host.navigationItem.leftBarButtonItem = backButton
        }
        // 侧滑分层：一级页宿主手势滑回插件管理；二级页关宿主手势
        // （滑了会直接跳出），改由内层栈手势/兜底边缘手势退回一级。
        // 深度变化靠 KVO 立刻同步，退回一级后宿主手势马上恢复。
        let popEnabled = depth <= 1
        if outer.interactivePopGestureRecognizer?.isEnabled != popEnabled {
            outer.interactivePopGestureRecognizer?.isEnabled = popEnabled
        }
        if let innerPop = inner?.interactivePopGestureRecognizer {
            // 内层导航栏被藏掉时，系统默认会禁用内层侧滑返回
            // （UINavigationController 自己的手势代理查导航栏显隐）。
            // 把内层手势代理接过来、只按深度放行，恢复系统跟手转场：
            // 二级页左滑跟手退回一级，一级页交给宿主手势滑回插件管理。
            if innerPop.delegate !== self { innerPop.delegate = self }
            if innerPop.isEnabled != !popEnabled { innerPop.isEnabled = !popEnabled }
        }
    }

    /// 分层返回：二级页先退一级设置，一级页才退插件管理
    @objc private func backTapped() {
        if let inner = innerNavigationController, inner.viewControllers.count > 1 {
            inner.popViewController(animated: true)
        } else if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.syncHostBar() }
    }

    /// 兜底边缘左滑：只在二级页、且内层系统转场没在跑时触发退回一级，
    /// 避免和内层 interactivePop 双触发退两层。
    @objc private func edgePanned(_ g: UIScreenEdgePanGestureRecognizer) {
        guard g.state == .ended, g.translation(in: view).x > 60,
              let inner = innerNavigationController, inner.viewControllers.count > 1,
              inner.transitionCoordinator == nil else { return }
        inner.popViewController(animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.syncHostBar() }
    }
}

extension JuDuoSettingsHostingController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // 兜底边缘手势与内层系统手势不要同时识别，避免一次滑动退两层；
        // 内层系统手势优先（跟手），兜底只在它没接住时靠 ended 触发。
        if gestureRecognizer === edgePan || other === edgePan { return false }
        return true
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只在二级页接管边缘滑动；一级页让宿主系统手势滑回插件管理
        (innerNavigationController?.viewControllers.count ?? 1) > 1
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
