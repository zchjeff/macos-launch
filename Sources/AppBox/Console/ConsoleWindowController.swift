import AppBoxCore
import AppKit
import SwiftUI

/// 控制台窗口的生命周期。
///
/// 与覆盖层不同，控制台是常规窗口：有标题栏、能被拖动缩放、关掉不销毁——
/// 下次点 Dock 图标直接复用，视图模型里选中的分组和列表滚动位置都还在。
@MainActor
final class ConsoleWindowController {
    private let model: ConsoleModel
    /// 工具的状态挂在这里而不是视图上：控制台窗口关掉只是 `orderOut`，
    /// 这个控制器还在，所以工具的输入能一直留到退出进程。
    private let toolbox: ToolboxModel
    private var window: NSWindow?

    init(service: LibraryService) {
        model = ConsoleModel(service: service, loginItem: SMAppServiceLoginItemController())
        // 二维码出图要用 CoreImage，实现在这一层注入（`AppBoxCore` 不依赖系统框架）。
        // SSH 密钥同理：Core 只放纯规则，起子进程与写盘由 `ProcessSSHKeyInstaller` 承担。
        toolbox = ToolboxModel(
            qrRenderer: CoreImageQRCodeRenderer(),
            sshKeyInstaller: ProcessSSHKeyInstaller()
        )
    }

    /// 每次打开都重读一遍分组结构：控制台关着的时候，覆盖层那边可能已经拖过了。
    func show() {
        present()
        Task { await model.refresh() }
    }

    /// 首启：打开控制台并直接进入引导整理。
    func showSetup() {
        present()
        Task { await model.beginSetup() }
    }

    /// 打开控制台并亮出设置面板（菜单 ⌘, 走这条路）。
    func showSettings() {
        present()
        model.isShowingSettings = true
    }

    /// 目录变更后送进来的新快照。
    ///
    /// 只在这个窗口正开着的时候更新：关着的时候模型里的东西没人看，
    /// 下次 `show()` 本来就会重读一遍（而且那时候读到的只会更新）。
    func apply(_ snapshot: LibrarySnapshot) {
        guard window?.isVisible == true else { return }
        model.apply(snapshot)
    }

    private func present() {
        let window = self.window ?? makeWindow()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = AppBoxIdentity.displayName
        window.contentMinSize = NSSize(width: 720, height: 440)
        // 控制器一直持有这个窗口，关掉只是 orderOut；不关掉这个开关，
        // AppKit 会在 close 时把窗口释放掉，再打开就是访问已释放对象。
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ConsoleView(model: model, toolbox: toolbox))
        window.center()
        // 记住用户摆的位置和调的大小，下次打开还在那儿。
        window.setFrameAutosaveName("AppBoxConsole")
        return window
    }
}
