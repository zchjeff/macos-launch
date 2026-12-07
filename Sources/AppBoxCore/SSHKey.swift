import Foundation

/// SSH 密钥工具的生成参数。
///
/// 只做 ed25519：GitHub 从 2022-03-15 起不再接受 DSA，RSA 只剩「兼容老客户端」这一条理由，
/// 而新生效钥的官方推荐就是 ed25519。一个选项就够了——少一个下拉框，少一次选错。
public struct SSHKeyOptions: Hashable, Sendable {
    /// 私钥保存目录，支持 `~`。
    public var directory: String
    /// 私钥文件名（不含 `.pub`）。公钥会自动存成同名 `.pub`。
    public var fileName: String
    /// 公钥尾部的注释。留空则交给 `ssh-keygen` 填成 `user@host`。
    public var comment: String
    /// 私钥口令。空字符串表示不设口令。
    public var passphrase: String
    /// 生成后是否把私钥加入 ssh-agent 并存入登录钥匙串。
    public var addsToAgent: Bool
    /// 生成后是否在 `~/.ssh/config` 里补一条 github.com 的配置。
    public var updatesSSHConfig: Bool

    public init(
        directory: String = SSHKey.defaultDirectory,
        fileName: String = SSHKey.defaultFileName,
        comment: String = "",
        passphrase: String = "",
        addsToAgent: Bool = true,
        updatesSSHConfig: Bool = true
    ) {
        self.directory = directory
        self.fileName = fileName
        self.comment = comment
        self.passphrase = passphrase
        self.addsToAgent = addsToAgent
        self.updatesSSHConfig = updatesSSHConfig
    }
}

/// SSH 密钥工具的常量与纯规则。
///
/// 这里**只做判断，不碰磁盘**：路径能不能用、命令该带哪些参数、公钥长什么样。
/// 真正起子进程、建目录、改权限在应用层的 `ProcessSSHKeyInstaller`，
/// 与二维码「Core 只管载荷、CoreImage 只负责出图」是同一种分层。
public enum SSHKey {
    /// 默认目录。`~` 在 `SSHKeyPaths` 里展开。
    public static let defaultDirectory = "~/.ssh"
    /// 默认文件名。用户可以在界面上改。
    public static let defaultFileName = "id_ed25519"
    /// 唯一支持的算法。
    public static let algorithm = "ed25519"
    /// ed25519 公钥行的前缀。
    public static let publicKeyPrefix = "ssh-ed25519 "
    /// 文件名长度上限。远大于正常用法，只是挡住「把一整段话粘进文件名」。
    public static let maximumFileNameLength = 64

    /// GitHub「Add new SSH key」页面。GitHub 不支持用 URL 预填 Title / Key，
    /// 所以只能打开页面 + 把公钥放进剪贴板。
    public static let githubAddKeyURL = URL(string: "https://github.com/settings/ssh/new")!
    /// 验证配置是否生效的命令，界面上原样展示给用户。
    public static let githubVerificationCommand = "ssh -T git@github.com"

    // MARK: - 文件名

    /// 校验并规范化文件名。
    ///
    /// 只允许「一个文件名」：带 `/` 就会被拼成别的目录，带控制字符则会在
    /// 终端输出里搅乱诊断信息。空白在两端会被去掉，中间允许（`我的 mac` 是合法文件名）。
    public static func validateFileName(_ raw: String) throws(SSHKeyError) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .emptyFileName }
        guard name != ".", name != ".." else { throw .invalidFileName(raw) }
        guard name.count <= maximumFileNameLength else { throw .invalidFileName(raw) }
        guard !name.hasSuffix(".pub") else { throw .publicSuffixInFileName }
        guard name.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0 != "/" }) else {
            throw .invalidFileName(raw)
        }
        return name
    }

    // MARK: - 命令行

    /// `ssh-keygen` 的参数。
    ///
    /// **不传 `-N`**：口令走 stdin（见 `passphraseInput(for:)`），免得它出现在
    /// `ps` 的命令行里。`-q` 只压掉「已生成」这类寒暄，不会改变行为。
    public static func arguments(for options: SSHKeyOptions, privateKeyPath: String) -> [String] {
        var arguments = ["-q", "-t", algorithm, "-f", privateKeyPath]
        let comment = options.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty {
            arguments += ["-C", comment]
        }
        return arguments
    }

    /// 喂给 `ssh-keygen` 的标准输入。
    ///
    /// 它会连着问两遍口令（「Enter passphrase」与「Enter same passphrase again」），
    /// 所以这里回两行。没有口令时就是两个空行——同样要回，否则 `ssh-keygen`
    /// 会停在提示上等输入。口令本身不能含换行（那会把两行拆错），由
    /// `SSHKeyPaths` 在入口处拒绝。
    public static func passphraseInput(for options: SSHKeyOptions) -> Data {
        Data("\(options.passphrase)\n\(options.passphrase)\n".utf8)
    }

    // MARK: - 产物校验

    /// 公钥行是不是一把 ed25519 公钥。
    ///
    /// 只认 `<算法> <base64> [注释]` 这个形状：生成成功却拿到别的东西，
    /// 说明环境里有东西不对，宁可报错也不要让用户把一段坏文本粘进 GitHub。
    public static func isValidPublicKey(_ text: String) -> Bool {
        let fields = text.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2, String(fields[0]) == "ssh-" + algorithm else {
            return false
        }
        return Data(base64Encoded: String(fields[1])) != nil
    }

    /// 从 `ssh-keygen -l -f` 的输出里取指纹。
    ///
    /// 输出形如 `256 SHA256:kbpb… comment (ED25519)`；只取 `SHA256:` 那一段，
    /// 前半截是位数、后半截随注释变化，都不该跟着走。
    public static func fingerprint(fromKeygenListing listing: String) -> String? {
        listing
            .split(whereSeparator: \.isWhitespace)
            .first { $0.hasPrefix("SHA256:") }
            .map(String.init)
    }

    // MARK: - 展示

    /// 把绝对路径缩成 `~/…`，界面与提示里都用这个形式。
    public static func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

/// 一对已经落盘的密钥。
public struct SSHKeyPair: Hashable, Sendable {
    public let privateKeyPath: String
    public let publicKeyPath: String
    /// 公钥整行（含注释），用来复制、也用来展示。
    public let publicKey: String
    /// `SHA256:…`；取不到时为 nil——指纹只是便利信息，不该因为它失败就否掉整把密钥。
    public let fingerprint: String?

    public init(privateKeyPath: String, publicKeyPath: String, publicKey: String, fingerprint: String?) {
        self.privateKeyPath = privateKeyPath
        self.publicKeyPath = publicKeyPath
        self.publicKey = publicKey
        self.fingerprint = fingerprint
    }
}

/// 生成过程中某一步的说法。
///
/// 带 `isWarning` 而不是让界面去猜文案里有没有「失败」：附带动作失败是**正常的半成功**，
/// 密钥已经落盘，界面该用黄色提醒而不是红色报错。
public struct SSHKeyNote: Hashable, Sendable {
    public let text: String
    public let isWarning: Bool

    public init(text: String, isWarning: Bool = false) {
        self.text = text
        self.isWarning = isWarning
    }
}

/// 一次生成的结果，连同附带动作的说法。
///
/// 附带动作（ssh-agent、`~/.ssh/config`）失败**不**让整次生成失败：密钥已经在磁盘上了，
/// 这时报错只会让用户以为白生成了一遍。失败写进 `notes`，界面照实说。
public struct SSHKeyInstallation: Hashable, Sendable {
    public let pair: SSHKeyPair
    /// 每一步的说法，按执行顺序。成功的步骤也留一句，界面不必自己拼文案。
    public let notes: [SSHKeyNote]
    public let didAddToAgent: Bool
    public let didUpdateConfig: Bool

    public init(pair: SSHKeyPair, notes: [SSHKeyNote], didAddToAgent: Bool, didUpdateConfig: Bool) {
        self.pair = pair
        self.notes = notes
        self.didAddToAgent = didAddToAgent
        self.didUpdateConfig = didUpdateConfig
    }
}

/// 生成密钥时的失败原因。
public enum SSHKeyError: Error, Equatable, Sendable {
    case emptyDirectory
    /// 目录不是绝对路径（`~` 展开后仍不以 `/` 开头）。
    case invalidDirectory(String)
    /// 口令里含换行：`ssh-keygen` 按行读口令，喂进去会被拆成两半。
    case invalidPassphrase
    case emptyFileName
    case invalidFileName(String)
    case publicSuffixInFileName
    /// 目标已存在。绝不覆盖：这里的每一条都是用户的真实密钥。
    case targetExists(String)
    case directoryUnavailable(String)
    case commandUnavailable(String)
    case commandTimedOut(String)
    case keygenFailed(code: Int32, message: String)
    /// 私钥权限不是 0600。宁可失败，也不留一把别人读得到的私钥。
    case insecurePrivateKeyPermissions
    case publicKeyUnreadable(String)
    case unexpectedPublicKey(String)
    case saveFailed(String)

    public var localizedDescription: String {
        switch self {
        case .emptyDirectory:
            "请填写私钥保存目录。"
        case .invalidDirectory(let path):
            "目录「\(path)」不是绝对路径，请用 ~/… 或 /… 的形式。"
        case .invalidPassphrase:
            "口令不能包含换行。"
        case .emptyFileName:
            "请填写私钥文件名。"
        case .invalidFileName(let name):
            "文件名「\(name)」不合法：不能含 / 或控制字符，最长 \(SSHKey.maximumFileNameLength) 个字符。"
        case .publicSuffixInFileName:
            "文件名不用带 .pub——公钥会自动存成同名的 .pub 文件。"
        case .targetExists(let path):
            "「\(path)」已经存在。为免覆盖已有密钥，请换一个文件名。"
        case .directoryUnavailable(let path):
            "无法创建或写入目录「\(path)」，请检查路径与权限。"
        case .commandUnavailable(let path):
            "找不到可执行的「\(path)」。"
        case .commandTimedOut(let command):
            "「\(command)」长时间没有结束，已中止。"
        case .keygenFailed(let code, let message):
            "ssh-keygen 失败（退出码 \(code)）：\(message)"
        case .insecurePrivateKeyPermissions:
            "生成的私钥权限不是 0600，已中止并清理。"
        case .publicKeyUnreadable(let path):
            "生成了私钥，但读不到公钥「\(path)」。"
        case .unexpectedPublicKey(let preview):
            "生成的公钥内容不合预期：\(preview)"
        case .saveFailed(let path):
            "保存密钥文件到「\(path)」失败。"
        }
    }
}

/// 同时实现 `LocalizedError` 是为了「以 `any Error` 的身份被捕获」时也能拿到人话。
///
/// 生成动作要跨过协议端口，捕获处看到的是 `any Error`；只留上面的
/// `localizedDescription` 的话，那里只会得到系统默认的
/// 「The operation couldn't be completed…」。两处都留着：具体类型用前者，
/// 抹成 `any Error` 之后靠后者。
extension SSHKeyError: LocalizedError {
    public var errorDescription: String? { localizedDescription }
}

/// 已经校验过的保存位置。
///
/// 单独成类型是为了让「路径怎么拼、`~` 怎么展开、文件名能不能用」脱离界面直接测：
/// 这是整条链路里唯一能在单元测试里完全确定的部分。
public struct SSHKeyPaths: Hashable, Sendable {
    public let directory: URL
    public let privateKey: URL
    public let publicKey: URL

    public init(options: SSHKeyOptions) throws(SSHKeyError) {
        let rawDirectory = options.directory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawDirectory.isEmpty else { throw .emptyDirectory }
        guard !options.passphrase.contains(where: \.isNewline) else { throw .invalidPassphrase }

        let expanded = (rawDirectory as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw .invalidDirectory(rawDirectory) }

        let name = try SSHKey.validateFileName(options.fileName)
        let directory = URL(fileURLWithPath: expanded, isDirectory: true)
        self.directory = directory
        self.privateKey = directory.appendingPathComponent(name)
        self.publicKey = directory.appendingPathComponent(name + ".pub")
    }

    public var directoryDisplayPath: String { SSHKey.abbreviate(directory.path) }
    public var privateKeyDisplayPath: String { SSHKey.abbreviate(privateKey.path) }
    public var publicKeyDisplayPath: String { SSHKey.abbreviate(publicKey.path) }
}

/// 生成密钥的端口。
///
/// 与 `QRCodeRendering` 同一种注入方式：Core 定义协议，应用层注入真正干活的实现，
/// 测试注入假的。这样「点一下按钮之后状态怎么走」能测，而不必真去写用户的 `~/.ssh`。
public protocol SSHKeyInstalling: Sendable {
    /// 生成密钥对，并按 `options` 执行附带动作。
    ///
    /// 只有「密钥没生成出来」才抛错；附带动作失败写在 `SSHKeyInstallation.notes` 里。
    func install(options: SSHKeyOptions) throws -> SSHKeyInstallation
}

/// 没有接入实现时的占位：永远报「环境不支持」。
///
/// 与 `UnavailableQRCodeRenderer` 同理——宁可明确失败，也不假装生成成功。
public struct UnavailableSSHKeyInstaller: SSHKeyInstalling {
    public init() {}

    public func install(options: SSHKeyOptions) throws -> SSHKeyInstallation {
        throw SSHKeyError.commandUnavailable("/usr/bin/ssh-keygen")
    }
}

extension SSHKeyInstalling where Self == UnavailableSSHKeyInstaller {
    public static var unavailable: Self { Self() }
}

/// 一次生成尝试的结果。
///
/// 用枚举而不是 `Result<_, any Error>`：`.failed` 只带一句能直接展示的说法，
/// 这样整个值在 `Task.detached` 与主线程之间传递时是 `Sendable` 的，不必再包装错误。
public enum SSHKeyOutcome: Sendable {
    case succeeded(SSHKeyInstallation)
    case failed(String)
}
