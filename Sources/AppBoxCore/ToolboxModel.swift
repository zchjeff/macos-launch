import Foundation
import Observation

/// 工具箱的状态。
///
/// 与 `ConsoleModel` 平级而不是塞进去：后者管的是「应用与分组」，工具与它毫无关系，
/// 混在一起会让那 388 行继续膨胀，也会让「目录变更时落回未分类」那类规则误伤工具态。
///
/// ## 关于「无状态」
/// 工具不往磁盘写任何东西：不进配置文件、不进 `schemaVersion`、不参与方案导入导出。
/// 但**内存里的输入要留住**——切到别的工具再切回来、或者把控制台窗口关掉再打开，
/// 刚才粘进去的内容必须还在，只有退出进程才该忘。
///
/// 这就是为什么状态挂在这里，而不是视图的 `@State`：控制台右栏是「按选中项分支」
/// 渲染出来的，切一次选中项 SwiftUI 就可能重建那棵子树，`@State` 会随之蒸发。
@MainActor
@Observable
public final class ToolboxModel {
    /// 当前选中的工具。nil 表示没在用工具（用户在分组或失效列表那边）。
    public var selectedTool: ToolIdentifier?

    /// 各工具自己的工作区状态，按工具分开存。
    ///
    /// 存进字典而不是一个 `switch` 里现取：工具的输入要能跨「切走再切回」保留，
    /// 每次新建一个 workspace 就等于把用户粘的东西扔掉。
    public private(set) var json = JSONToolWorkspace()
    public private(set) var qrCode = QRCodeWorkspace()
    public private(set) var wifi = WiFiQRCodeWorkspace()
    public private(set) var password = PasswordGeneratorWorkspace()
    public private(set) var sshKey = SSHKeyWorkspace()

    /// 正在跑的那次计算。切输入很快时，只认最后一次的结果——
    /// 否则先发起的慢计算回来晚了，会用旧结果盖掉新结果。
    private var computeTask: Task<Void, Never>?
    /// 当前正在算的输入指纹，用来丢弃过期结果。
    private var pendingFingerprint: String?

    private let qrRenderer: any QRCodeRendering
    private let sshKeyInstaller: any SSHKeyInstalling

    public init(
        qrRenderer: any QRCodeRendering = .unavailable,
        sshKeyInstaller: any SSHKeyInstalling = .unavailable
    ) {
        self.qrRenderer = qrRenderer
        self.sshKeyInstaller = sshKeyInstaller
    }

    // MARK: - 选中项

    public func select(_ tool: ToolIdentifier?) {
        selectedTool = tool
        guard let tool else { return }
        recompute(tool)
    }

    // MARK: - JSON

    public func setJSONInput(_ text: String) {
        json.input = text
        recompute(.jsonFormatter, debounce: true)
    }

    public func setJSONIndent(_ indent: JSONTool.Indent) {
        json.indent = indent
        recompute(.jsonFormatter)
    }

    public func setJSONCompact(_ compact: Bool) {
        json.isCompact = compact
        recompute(.jsonFormatter)
    }

    /// 把输入换成格式化后的结果（「用格式化结果替换输入」）。
    public func adoptJSONOutput() {
        guard json.adoptOutput() else { return }
        recompute(.jsonFormatter)
    }

    // MARK: - 二维码

    public func setQRCodeInput(_ text: String) {
        qrCode.input = text
        recompute(.qrCode, debounce: true)
    }

    public func setQRCodeOptions(_ options: QRCodeOptions) {
        qrCode.options = options
        recompute(.qrCode)
    }

    /// 换用一套美化样式（颜色 / 形状 / Logo）。
    ///
    /// 与 `setQRCodeOptions` 分开只为让视图意图更直白：改的是样式而不是编码参数。
    /// 两者最终都落到 `qrCode.options` 上，同样触发立即重算（样式改动没有连续性，不必防抖）。
    public func setQRCodeStyle(_ style: QRCodeStyle) {
        var options = qrCode.options
        options.style = style
        setQRCodeOptions(options)
    }

    // MARK: - WiFi 二维码
    //
    // 与通用二维码同一套「输入指纹 + 防抖 + 过期丢弃」编排：用户在一个字段里连着敲时
    // 防抖，改加密方式/隐藏开关/颜色这类无连续性的参数时立即算。

    public func setWiFiSSID(_ ssid: String) {
        wifi.ssid = ssid
        recompute(.wifiQRCode, debounce: true)
    }

    public func setWiFiPassword(_ password: String) {
        wifi.password = password
        recompute(.wifiQRCode, debounce: true)
    }

    public func setWiFiEncryption(_ encryption: WiFiEncryption) {
        wifi.encryption = encryption
        recompute(.wifiQRCode)
    }

    public func setWiFiHidden(_ hidden: Bool) {
        wifi.isHidden = hidden
        recompute(.wifiQRCode)
    }

    public func setWiFiOptions(_ options: QRCodeOptions) {
        wifi.options = options
        recompute(.wifiQRCode)
    }

    /// 换 WiFi 二维码的美化样式（颜色等），与 `setQRCodeStyle` 同理只是落到 wifi 上。
    public func setWiFiStyle(_ style: QRCodeStyle) {
        var options = wifi.options
        options.style = style
        setWiFiOptions(options)
    }

    // MARK: - 随机密码
    //
    // 与 JSON / 二维码不同：密码不接入 `recompute` 的「输入指纹 + 防抖 + 过期丢弃」编排。
    // 那套机器是为「用户连着敲字、昂贵计算在飞」准备的；密码没有输入框，生成又是
    // 同步且瞬间完成的，套上去只会平添一次延迟和一个恒真的指纹闸门。
    // 所以这里参数只改状态、不重生成，生成由「生成密码」按钮或首次进入显式触发。

    /// 改长度：只存参数，不动已生成的密码（否则拖动长度时每挪一格都在跳新密码）。
    public func setPasswordLength(_ length: Int) {
        password.options.length = min(max(length, PasswordGenerator.minimumLength), PasswordGenerator.maximumLength)
    }

    public func setPasswordIncludesLowercase(_ enabled: Bool) {
        password.options.includesLowercase = enabled
    }

    public func setPasswordIncludesUppercase(_ enabled: Bool) {
        password.options.includesUppercase = enabled
    }

    public func setPasswordIncludesDigits(_ enabled: Bool) {
        password.options.includesDigits = enabled
    }

    public func setPasswordIncludesSymbols(_ enabled: Bool) {
        password.options.includesSymbols = enabled
    }

    public func setPasswordExcludesAmbiguous(_ enabled: Bool) {
        password.options.excludesAmbiguous = enabled
    }

    /// 生成一个新密码（「生成密码 / 重新生成」按钮）。
    public func generatePassword() {
        password.generate()
    }

    /// 首次进入时给一个默认密码，免得右栏一片空白。
    ///
    /// 只在「还没有密码」时生成：切走再切回时密码仍在（非空），不会被新随机覆盖——
    /// 与「切工具不丢内容」这条边界一致。字符集全空导致上一次生成失败时，这里会再试一次，
    /// 结果依旧是空 + 提示，没有副作用。
    public func ensureInitialPassword() {
        guard password.password.isEmpty else { return }
        password.generate()
    }

    // MARK: - SSH 密钥
    //
    // 与随机密码同一类：参数改动只存状态，生成是显式动作。区别在于这次的动作有副作用
    // （写磁盘、起子进程、可能改 ~/.ssh/config），所以它走注入的 `sshKeyInstaller`，
    // 并且整段放到后台任务里跑——`ssh-keygen` 是同步的，留在主线程会卡住界面。

    public func setSSHKeyDirectory(_ directory: String) {
        sshKey.options.directory = directory
    }

    public func setSSHKeyFileName(_ fileName: String) {
        sshKey.options.fileName = fileName
    }

    public func setSSHKeyComment(_ comment: String) {
        sshKey.options.comment = comment
    }

    public func setSSHKeyPassphrase(_ passphrase: String) {
        sshKey.options.passphrase = passphrase
    }

    public func setSSHKeyAddsToAgent(_ enabled: Bool) {
        sshKey.options.addsToAgent = enabled
    }

    public func setSSHKeyUpdatesConfig(_ enabled: Bool) {
        sshKey.options.updatesSSHConfig = enabled
    }

    /// 生成并保存（「生成并保存」按钮）。
    ///
    /// 参数不合法时**不**起任务，直接把原因写进工作区：否则错误要绕一圈后台才回来，
    /// 界面会先闪一下「正在生成」。
    public func generateSSHKey() {
        guard !sshKey.isInstalling, !sshKey.alreadyInstalled else { return }
        if let message = sshKey.validationMessage {
            sshKey.fail(message)
            return
        }

        let options = sshKey.options
        let installer = sshKeyInstaller
        sshKey.begin()

        Task { [weak self] in
            // 起子进程、读写磁盘、可能弹钥匙串授权，都不能占着主线程。
            let outcome = await Task.detached(priority: .userInitiated) {
                do {
                    return SSHKeyOutcome.succeeded(try installer.install(options: options))
                } catch {
                    // 走协议端口之后这里看到的是 `any Error`，显式取回自有文案。
                    return SSHKeyOutcome.failed((error as? SSHKeyError)?.localizedDescription ?? error.localizedDescription)
                }
            }.value

            guard let self else { return }
            switch outcome {
            case .succeeded(let installation):
                self.sshKey.finish(installation)
            case .failed(let message):
                self.sshKey.fail(message)
            }
        }
    }

    /// 重算某个工具。
    ///
    /// - Parameter debounce: 是否为「用户还在敲字」的连续输入。
    ///   连续输入要等一小会儿再算，否则每敲一个字符就重画一次二维码、
    ///   对整份 JSON 重排一遍，纯属浪费——而结果完全相同。
    ///   参数类改动（换缩进、换纠错级别）没有这种连续性，立即算。
    public func recompute(_ tool: ToolIdentifier, debounce: Bool = false) {
        computeTask?.cancel()

        // 先算指纹再起任务：慢计算回来时用它判断自己是不是过期了。
        // 按工具分支取各自的输入与参数：wifi 的「输入」是各字段原始拼接，options 走自己那份。
        let fingerprint: String
        switch tool {
        case .jsonFormatter:
            fingerprint = ToolboxFingerprint.make(.jsonFormatter, input: json.input, indent: json.indent, isCompact: json.isCompact, options: QRCodeOptions())
        case .qrCode:
            fingerprint = ToolboxFingerprint.make(.qrCode, input: qrCode.input, indent: json.indent, isCompact: json.isCompact, options: qrCode.options)
        case .wifiQRCode:
            fingerprint = ToolboxFingerprint.make(.wifiQRCode, input: wifi.fingerprintInput, indent: json.indent, isCompact: json.isCompact, options: wifi.options)
        default:
            fingerprint = ToolboxFingerprint.make(tool, input: "", indent: json.indent, isCompact: json.isCompact, options: QRCodeOptions())
        }
        pendingFingerprint = fingerprint

        // 用任务自己的副本去算，避免算的过程中用户又改了输入、
        // 读到一半新一半旧的混合状态。
        let jsonSnapshot = json
        let qrSnapshot = qrCode
        let wifiSnapshot = wifi
        let renderer = qrRenderer

        computeTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(180))
                if Task.isCancelled { return }
            }

            var nextJSON = jsonSnapshot
            var nextQR = qrSnapshot
            var nextWiFi = wifiSnapshot
            switch tool {
            case .jsonFormatter:
                nextJSON.compute()
            case .qrCode:
                nextQR.compute(renderer: renderer)
            case .wifiQRCode:
                nextWiFi.compute(renderer: renderer)
            default:
                return
            }
            if Task.isCancelled { return }

            guard let self else { return }
            // 过期结果直接丢掉：用户的输入已经往前走了，拿旧结果填上去就是骗人。
            guard self.pendingFingerprint == fingerprint else { return }
            switch tool {
            case .jsonFormatter: self.json = nextJSON
            case .qrCode: self.qrCode = nextQR
            case .wifiQRCode: self.wifi = nextWiFi
            default: break
            }
        }
    }
}
