import Foundation

/// 用来判断一次计算是否已经过期的指纹。
///
/// 单独抽出来，是因为它承担着**最容易写错、又最难发现**的一条保证：
/// 用户连着敲字时会有多次计算在飞，先发起的慢计算可能后回来。
/// 少了这道判断，它会用旧输入的结果盖掉新结果——界面显示的文本与输入框对不上，
/// 而且看起来像是「工具算错了」。
///
/// 与 `ConsoleSelectionValidity` 同样的理由独立成类型：留在 `ToolboxModel`
/// （带 `@Observable` 宏）里的话，这条规则只能靠手点界面碰运气验证。
public enum ToolboxFingerprint {
    /// 只要会影响结果的输入或参数变了，指纹就变。
    public static func make(
        _ tool: ToolIdentifier,
        input: String,
        indent: JSONTool.Indent,
        isCompact: Bool,
        options: QRCodeOptions
    ) -> String {
        switch tool {
        case .jsonFormatter:
            "json|\(indent)|\(isCompact)|\(input.hashValue)"
        case .qrCode:
            // 不用 `\(options)` 的默认反射描述：那会把整段 Logo PNG 字节拼进字符串，
            // 既臃肿又拖慢比较。用 style 的轻量 token 单独承担美化参数的变化。
            "qr|\(options.correctionLevel)|\(options.scale)|\(options.quietZone)|\(options.style.fingerprintToken)|\(input.hashValue)"
        case .wifiQRCode:
            // `input` 这里是 WiFi 各字段的原始拼接（见 `WiFiQRCodeWorkspace.fingerprintInput`）：
            // 载荷本身可能因校验失败而算不出，但任一字段挪动都该让这次计算作废。
            "wifi|\(input.hashValue)|\(options.correctionLevel)|\(options.scale)|\(options.quietZone)|\(options.style.fingerprintToken)"
        default:
            "\(tool.rawValue)|"
        }
    }
}

/// JSON 工具的界面状态。
///
/// 输入、参数、结果放在同一个值类型里，是为了让「改了什么 → 结果变成什么」
/// 能脱离视图与异步编排直接测。`ToolboxModel` 只负责把界面事件转成这里的方法调用。
public struct JSONToolWorkspace: Equatable, Sendable {
    public var input: String = ""
    public var indent: JSONTool.Indent = .spaces(2)
    /// 压成单行。与 `indent` 互斥——压缩时缩进不起作用。
    public var isCompact: Bool = false

    public private(set) var output: String?
    public private(set) var failure: JSONTool.Failure?

    public init() {}

    /// 输入是否为空（只有空白也算空）。
    ///
    /// 空输入不该报错：用户刚清空文本框就被红字骂一句，是纯粹的噪音。
    public var isEmpty: Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public mutating func compute() {
        guard !isEmpty else {
            output = nil
            failure = nil
            return
        }
        do {
            output = try JSONTool.reformat(input, indent: indent, compact: isCompact)
            failure = nil
        } catch {
            // 失败时必须清掉上一次的输出：留着旧结果会让用户以为「这次也格式化好了」。
            output = nil
            failure = error
        }
    }

    /// 用格式化后的结果替换输入。
    ///
    /// 没有输出时什么都不做：失败状态下按这个按钮不该把用户手写的文本换成空。
    /// 返回是否真的替换了，界面据此决定要不要给个提示。
    @discardableResult
    public mutating func adoptOutput() -> Bool {
        guard let output else { return false }
        input = output
        compute()
        return true
    }
}

/// 二维码工具的界面状态。
public struct QRCodeWorkspace: Equatable, Sendable {
    public var input: String = ""
    public var options: QRCodeOptions = QRCodeOptions()

    public private(set) var bitmap: QRCodeBitmap?
    public private(set) var errorMessage: String?

    public init() {}

    public var isEmpty: Bool {
        input.isEmpty
    }

    /// 算一次。
    ///
    /// 渲染器是**参数**而不是属性：出图要用 CoreImage，而本模块（`AppBoxCore`）
    /// 不依赖系统框架。传进来之后，测试就能用一个假渲染器把「容量校验先于渲染」
    /// 这类顺序约束测清楚，不必真的去画图。
    public mutating func compute(renderer: some QRCodeRendering) {
        guard !isEmpty else {
            bitmap = nil
            errorMessage = nil
            return
        }

        let payload: Data
        do {
            payload = try QRCode.payload(text: input, options: options)
        } catch {
            bitmap = nil
            errorMessage = error.localizedDescription
            return
        }

        guard let rendered = renderer.render(payload: payload, options: options) else {
            bitmap = nil
            errorMessage = "生成失败了：当前环境渲染不出二维码图像。"
            return
        }
        bitmap = rendered
        errorMessage = nil
    }
}

/// WiFi 二维码工具的界面状态。
///
/// 与通用二维码工具的区分：这里不直接让用户敲 `WIFI:` 文本（那串转义规则容易写错），
/// 而是把 SSID / 密码 / 加密 / 隐藏拆成表单字段，载荷由 `WiFiQRCode` 拼。拼好后
/// 复用同一套 `QRCode` 容量校验与 `QRCodeRendering` 出图，美化参数（颜色等）也走 `options`。
public struct WiFiQRCodeWorkspace: Equatable, Sendable {
    public var ssid: String = ""
    public var password: String = ""
    public var encryption: WiFiEncryption = .wpa
    public var isHidden: Bool = false
    public var options: QRCodeOptions = QRCodeOptions()

    public private(set) var bitmap: QRCodeBitmap?
    public private(set) var errorMessage: String?

    public init() {}

    /// SSID 是否为空（只有空白也算空）。
    ///
    /// 与通用二维码的「空输入不报错」同理：用户还没填名字时不该被红字骂，
    /// 直接清掉预览、留占位提示。
    public var isEmpty: Bool {
        ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 参与指纹的原始字段拼接（用分隔符连起，任一字段变化都会翻转指纹）。
    public var fingerprintInput: String {
        "\(ssid)\u{1F}\(password)\u{1F}\(encryption.rawValue)\u{1F}\(isHidden)"
    }

    /// 拼载荷 → 容量校验 → 出图。任一环节失败都清掉旧图并留下说法，不留旧结果骗人。
    public mutating func compute(renderer: some QRCodeRendering) {
        guard !isEmpty else {
            bitmap = nil
            errorMessage = nil
            return
        }

        let text: String
        do {
            text = try WiFiQRCode.payload(ssid: ssid, password: password, encryption: encryption, isHidden: isHidden)
        } catch {
            bitmap = nil
            errorMessage = error.localizedDescription
            return
        }

        let payload: Data
        do {
            payload = try QRCode.payload(text: text, options: options)
        } catch {
            bitmap = nil
            errorMessage = error.localizedDescription
            return
        }

        guard let rendered = renderer.render(payload: payload, options: options) else {
            bitmap = nil
            errorMessage = "生成失败了：当前环境渲染不出二维码图像。"
            return
        }
        bitmap = rendered
        errorMessage = nil
    }
}

/// 随机密码工具的界面状态。
///
/// 与 JSON / 二维码的「输入驱动重算」不同：密码没有输入框，只有参数与一次生成动作。
/// 参数改动**不**自动重生成（否则拖动长度时每挪一格密码都在跳），要用户显式点「生成密码」。
/// 生成的密码只活在这里（内存），从不落盘；切工具、关窗口都原样留着，退出进程才忘。
public struct PasswordGeneratorWorkspace: Equatable, Sendable {
    public var options: PasswordOptions = PasswordOptions()

    public private(set) var password: String = ""
    public private(set) var errorMessage: String?

    public init() {}

    /// 当前参数能否组出非空字符池。界面据此禁用「生成 / 复制」，不给无效结果。
    public var canGenerate: Bool {
        !PasswordGenerator.pool(options: options).isEmpty
    }

    /// 生成一个新密码（有放回抽样，允许重复）。
    ///
    /// 失败（字符集全空）时清掉旧密码并留下说法——留着上一个密码会让用户以为
    /// 「这次也生成了」，而实际是拿旧结果骗人。
    public mutating func generate() {
        do {
            password = try PasswordGenerator.generate(options: options)
            errorMessage = nil
        } catch {
            password = ""
            errorMessage = error.localizedDescription
        }
    }
}

/// SSH 密钥工具的界面状态。
///
/// 与随机密码一样是「一次显式动作」而不是输入驱动重算：生成要起子进程、写磁盘，
/// 不可能每敲一个字符跑一遍。参数只改状态，点「生成并保存」才真正执行。
public struct SSHKeyWorkspace: Equatable, Sendable {
    public var options: SSHKeyOptions = SSHKeyOptions()

    public private(set) var installation: SSHKeyInstallation?
    public private(set) var errorMessage: String?
    public private(set) var isInstalling: Bool = false

    public init() {}

    /// 参数当前是否可用。视图据此禁用按钮，避免用户点了才被红字骂。
    public var validationMessage: String? {
        do {
            _ = try SSHKeyPaths(options: options)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 这一次的结果是否就是当前参数指向的那个文件。
    ///
    /// 用来挡住「生成成功后手一抖又点一次」：那只会撞上「已存在」，
    /// 还会把刚展示出来的公钥清掉，用户就得去 Finder 里找文件了。
    public var alreadyInstalled: Bool {
        guard let installed = installation?.pair.privateKeyPath,
              let current = try? SSHKeyPaths(options: options) else { return false }
        return installed == current.privateKey.path
    }

    public var canInstall: Bool {
        !isInstalling && validationMessage == nil && !alreadyInstalled
    }

    /// 私钥最终会落在哪，界面上实时展示，省得用户对着两个输入框猜。
    public var previewPath: String {
        (try? SSHKeyPaths(options: options))?.privateKeyDisplayPath ?? "—"
    }

    /// 开始生成。清掉上一次的结果与错误：这一刻还没有任何结论。
    public mutating func begin() {
        isInstalling = true
        installation = nil
        errorMessage = nil
    }

    public mutating func finish(_ installation: SSHKeyInstallation) {
        isInstalling = false
        self.installation = installation
        errorMessage = nil
    }

    /// 失败时连旧结果一起清掉：否则界面还挂着上一次的公钥，看起来像是这次也成功了。
    public mutating func fail(_ message: String) {
        isInstalling = false
        installation = nil
        errorMessage = message
    }
}
