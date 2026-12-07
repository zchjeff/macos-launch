import AppBoxCore
import Foundation

/// 真正动磁盘的实现：调 `/usr/bin/ssh-keygen` 生成密钥对，按需加入 ssh-agent、写 `~/.ssh/config`。
///
/// 为什么放在应用层：`AppBoxCore` 里的 SSH 部分只有**纯规则**（文件名能不能用、
/// 命令该带哪些参数、公钥长什么样）。起子进程、建目录、改权限是副作用，和
/// `CoreImageQRCodeRenderer` 一样由这一层注入，`ToolboxModel` 只认协议。
struct ProcessSSHKeyInstaller: SSHKeyInstalling {
    /// 写死绝对路径而不是走 `PATH`：用户 shell 里的同名脚本不该被当成系统工具执行。
    private static let keygen = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    private static let addIdentity = URL(fileURLWithPath: "/usr/bin/ssh-add")
    /// 单纯生成/读取指纹是毫秒级；这个上限是用来兜住「意外停在交互提示上」的。
    private static let keygenTimeout: TimeInterval = 20
    /// `ssh-add` 可能弹钥匙串授权框，等用户点一下要留出余量；
    /// 但也不能无限等——「生成中」的状态总得有个尽头。
    private static let agentTimeout: TimeInterval = 45

    func install(options: SSHKeyOptions) throws -> SSHKeyInstallation {
        let paths = try SSHKeyPaths(options: options)
        try prepareDirectory(paths.directory)

        for url in [paths.privateKey, paths.publicKey] where exists(url) {
            throw SSHKeyError.targetExists(SSHKey.abbreviate(url.path))
        }

        // 先写到同目录的临时名，全部齐了再改名：中途失败不会留下「有私钥没公钥」
        // 的半套文件，也不会占住用户想要的文件名。
        let staging = paths.directory.appendingPathComponent(".appbox-ssh-\(UUID().uuidString)")
        let stagingPublic = staging.appendingPathExtension("pub")
        defer {
            try? FileManager.default.removeItem(at: staging)
            try? FileManager.default.removeItem(at: stagingPublic)
        }

        let generated = try run(
            Self.keygen,
            arguments: SSHKey.arguments(for: options, privateKeyPath: staging.path),
            input: SSHKey.passphraseInput(for: options)
        )
        guard generated.status == 0 else {
            throw SSHKeyError.keygenFailed(code: generated.status, message: Self.describe(generated.stderr))
        }
        // 权限由 ssh-keygen 自己设成 0600；这里再核一遍是因为「私钥被别人读到」
        // 比「这次没生成」糟得多，不能默认外部程序一定做对。
        guard posixPermissions(of: staging) == 0o600 else {
            throw SSHKeyError.insecurePrivateKeyPermissions
        }

        let publicKey = try readPublicKey(at: stagingPublic)
        let fingerprint = fingerprint(ofPublicKeyAt: stagingPublic)

        do {
            try move(staging, to: paths.privateKey)
            try move(stagingPublic, to: paths.publicKey)
        } catch {
            // 只成了一半就清掉，别把半套密钥留在用户目录里。
            try? FileManager.default.removeItem(at: paths.privateKey)
            try? FileManager.default.removeItem(at: paths.publicKey)
            throw error
        }

        let pair = SSHKeyPair(
            privateKeyPath: paths.privateKey.path,
            publicKeyPath: paths.publicKey.path,
            publicKey: publicKey,
            fingerprint: fingerprint
        )

        var notes: [SSHKeyNote] = []
        var didAddToAgent = false
        var didUpdateConfig = false

        if options.addsToAgent {
            if let failure = addToAgent(privateKeyAt: paths.privateKey, passphrase: options.passphrase) {
                notes.append(SSHKeyNote(text: "密钥已生成，但加入 ssh-agent 失败：\(failure)", isWarning: true))
            } else {
                didAddToAgent = true
                notes.append(SSHKeyNote(text: options.passphrase.isEmpty
                    ? "已加入 ssh-agent（本次登录期间有效）。"
                    : "已加入 ssh-agent，口令存进了登录钥匙串。"))
            }
        }

        if options.updatesSSHConfig {
            do {
                if try ensureGitHubConfig(privateKeyAt: paths.privateKey) {
                    didUpdateConfig = true
                    notes.append(SSHKeyNote(text: "已在 ~/.ssh/config 追加 github.com 的配置。"))
                } else {
                    notes.append(SSHKeyNote(text: "~/.ssh/config 里已有 github.com 的配置，未改动。"))
                }
            } catch {
                let reason = (error as? SSHKeyError)?.localizedDescription ?? error.localizedDescription
                notes.append(SSHKeyNote(text: "密钥已生成，但写 ~/.ssh/config 失败：\(reason)", isWarning: true))
            }
        }

        return SSHKeyInstallation(
            pair: pair,
            notes: notes,
            didAddToAgent: didAddToAgent,
            didUpdateConfig: didUpdateConfig
        )
    }

    // MARK: - 目录与目标

    /// 建目录（0700）或确认已有目录可用。已有目录的权限**不动**：那是用户的目录，
    /// 说不定是他特意放宽的，我们没有资格顺手收紧。
    private func prepareDirectory(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw SSHKeyError.directoryUnavailable(url.path) }
            return
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            throw SSHKeyError.directoryUnavailable(url.path)
        }
    }

    /// 目标是否存在。
    ///
    /// `attributesOfItem` 会跟随符号链接，悬空的链接它看不见；而悬空链接恰好会让
    /// `ssh-keygen` 在写入阶段才报错。所以单独看一次链接本身。
    private func exists(_ url: URL) -> Bool {
        if (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil { return true }
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func move(_ source: URL, to destination: URL) throws {
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            throw SSHKeyError.saveFailed(SSHKey.abbreviate(destination.path))
        }
    }

    private func posixPermissions(of url: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let value = attributes[.posixPermissions] as? NSNumber else { return nil }
        return value.intValue
    }

    // MARK: - 产物

    private func readPublicKey(at url: URL) throws -> String {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            throw SSHKeyError.publicKeyUnreadable(SSHKey.abbreviate(url.path))
        }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SSHKey.isValidPublicKey(line) else {
            throw SSHKeyError.unexpectedPublicKey(String(line.prefix(48)))
        }
        return line
    }

    private func fingerprint(ofPublicKeyAt url: URL) -> String? {
        guard let result = try? run(Self.keygen, arguments: ["-l", "-f", url.path]),
              result.status == 0 else { return nil }
        return SSHKey.fingerprint(fromKeygenListing: result.stdout)
    }

    // MARK: - 附带动作

    /// 把私钥交给 ssh-agent。
    ///
    /// 返回 nil 表示成功，否则是一句失败原因——附带动作失败不该让整次生成失败。
    private func addToAgent(privateKeyAt url: URL, passphrase: String) -> String? {
        var environment: [String: String]?
        var askpassScript: URL?
        defer {
            if let askpassScript { try? FileManager.default.removeItem(at: askpassScript) }
        }

        if !passphrase.isEmpty {
            // 无终端时 ssh-add 走 SSH_ASKPASS。口令放进 0700 的临时脚本、由环境变量传值，
            // 而不是塞进命令行：`ps` 看得到参数，看不到文件内容。
            let script = FileManager.default.temporaryDirectory
                .appendingPathComponent("appbox-askpass-\(UUID().uuidString)")
            let contents = "#!/bin/sh\nprintf '%s\\n' \"$APPBOX_SSH_PASSPHRASE\"\n"
            guard (try? contents.write(to: script, atomically: true, encoding: .utf8)) != nil else {
                return "无法创建临时口令脚本。"
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            askpassScript = script

            var variables = ProcessInfo.processInfo.environment
            variables["SSH_ASKPASS"] = script.path
            // force：即使没有 DISPLAY、stdin 也不是终端，也把口令提问交给 askpass。
            variables["SSH_ASKPASS_REQUIRE"] = "force"
            variables["APPBOX_SSH_PASSPHRASE"] = passphrase
            environment = variables
        }

        do {
            let result = try run(
                Self.addIdentity,
                arguments: ["--apple-use-keychain", url.path],
                environment: environment,
                timeout: Self.agentTimeout
            )
            return result.status == 0 ? nil : Self.describe(result.stderr)
        } catch {
            return (error as? SSHKeyError)?.localizedDescription ?? error.localizedDescription
        }
    }

    /// 在 `~/.ssh/config` 末尾补一段 github.com 配置。
    ///
    /// 返回是否真的改了。**只要文件里已经出现过 github.com 就一个字节都不动**：
    /// 用户可能配了 HostName 覆盖、多个 IdentityFile 或 ProxyCommand，
    /// 我们没有资格替他重写。
    private func ensureGitHubConfig(privateKeyAt url: URL) throws -> Bool {
        let sshDirectory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh", isDirectory: true)
        let config = sshDirectory.appendingPathComponent("config")
        try prepareDirectory(sshDirectory)

        let existing = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        if existing.range(of: "github.com", options: .caseInsensitive) != nil { return false }

        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        let block = """
        \(separator)Host github.com
          HostName github.com
          User git
          IdentityFile \(SSHKey.abbreviate(url.path))
          IdentitiesOnly yes
          AddKeysToAgent yes
          UseKeychain yes
        """
        let previousMode = posixPermissions(of: config) ?? 0o600
        // 原子写会换掉文件本身，权限得手动还原：config 里可能有用户的私有主机信息。
        try (existing + block).write(to: config, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: previousMode], ofItemAtPath: config.path)
        return true
    }

    // MARK: - 起子进程

    private struct CommandResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// 跑一个短命令，带超时。
    ///
    /// 不用 `readDataToEndOfFile` 边跑边读的写法：这些命令的输出只有几行，
    /// 不会撑满管道；先等进程结束再读反而让「超时」这条路径简单清楚。
    private func run(
        _ executable: URL,
        arguments: [String],
        input: Data? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval = ProcessSSHKeyInstaller.keygenTimeout
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw SSHKeyError.commandUnavailable(executable.path)
        }

        if let input {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: input)
        }
        // 一定要关：ssh-keygen 读到 EOF 才不会再等口令。
        try? stdinPipe.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            throw SSHKeyError.commandTimedOut(executable.lastPathComponent)
        }
        process.waitUntilExit()

        return CommandResult(
            status: process.terminationStatus,
            stdout: Self.text(stdoutPipe.fileHandleForReading.readDataToEndOfFile()),
            stderr: Self.text(stderrPipe.fileHandleForReading.readDataToEndOfFile())
        )
    }

    private static func text(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? ""
    }

    private static func describe(_ stderr: String) -> String {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "没有输出原因。" : text
    }
}
