import Foundation
import Testing

@testable import AppBoxCore

@Suite("SSH 密钥：文件名与路径")
struct SSHKeyPathTests {
    @Test("默认落到 ~/.ssh/id_ed25519，公钥是同一路径加 .pub")
    func defaults() throws {
        let paths = try SSHKeyPaths(options: SSHKeyOptions())
        #expect(paths.directory.path == ("~/.ssh" as NSString).expandingTildeInPath)
        #expect(paths.privateKey.lastPathComponent == "id_ed25519")
        #expect(paths.publicKey.lastPathComponent == "id_ed25519.pub")
        #expect(paths.privateKey.deletingLastPathComponent() == paths.directory)
    }

    @Test("`~` 会展开，绝对路径原样使用")
    func expandsTilde() throws {
        let paths = try SSHKeyPaths(options: SSHKeyOptions(directory: "~/keys", fileName: "work"))
        #expect(paths.directory.path == (NSHomeDirectory() as NSString).appendingPathComponent("keys"))
        #expect(paths.privateKey.path.hasSuffix("/keys/work"))
        #expect(paths.publicKey.path.hasSuffix("/keys/work.pub"))
    }

    @Test("文件名两端空白被去掉，中间空白保留")
    func trimsOuterWhitespace() throws {
        #expect(try SSHKey.validateFileName("  work mac  ") == "work mac")
    }

    @Test("空、带斜杠、控制字符、`.` 与 `..` 都拒绝")
    func rejectsBadNames() {
        for raw in ["", "   ", "a/b", ".", "..", "a\u{7}b", "x\u{0}y"] {
            #expect(
                catching { try SSHKey.validateFileName(raw) } as? SSHKeyError != nil,
                "「\(raw)」不该被当成文件名"
            )
        }
    }

    @Test("带 .pub 后缀的文件名拒绝：公钥会自己补")
    func rejectsPublicSuffix() {
        let error = catching { try SSHKey.validateFileName("id_ed25519.pub") } as? SSHKeyError
        #expect(error == .publicSuffixInFileName)
    }

    @Test("超长文件名拒绝")
    func rejectsLongNames() {
        let name = String(repeating: "a", count: SSHKey.maximumFileNameLength + 1)
        #expect(catching { try SSHKey.validateFileName(name) } as? SSHKeyError != nil)
    }

    @Test("相对目录拒绝，空目录另外报")
    func rejectsRelativeAndEmptyDirectories() {
        #expect(catching { try SSHKeyPaths(options: SSHKeyOptions(directory: "keys")) } as? SSHKeyError
                == .invalidDirectory("keys"))
        #expect(catching { try SSHKeyPaths(options: SSHKeyOptions(directory: "  ")) } as? SSHKeyError
                == .emptyDirectory)
    }

    @Test("口令含换行拒绝：ssh-keygen 按行读口令，换行会把口令拆成两半")
    func rejectsMultilinePassphrase() {
        let error = catching {
            try SSHKeyPaths(options: SSHKeyOptions(passphrase: "a\nb"))
        } as? SSHKeyError
        #expect(error == .invalidPassphrase)
    }
}

@Suite("SSH 密钥：命令行与产物校验")
struct SSHKeyCommandTests {
    @Test("只生成 ed25519，且口令绝不出现在参数里（改走 stdin）")
    func argumentsKeepPassphraseOutOfArgv() {
        let options = SSHKeyOptions(fileName: "k", comment: "me@example.com", passphrase: "s3cret")
        let arguments = SSHKey.arguments(for: options, privateKeyPath: "/tmp/k")

        #expect(Array(arguments.prefix(4)) == ["-q", "-t", "ed25519", "-f"])
        #expect(arguments.contains("/tmp/k"))
        #expect(arguments.contains("-C"))
        #expect(arguments.contains("me@example.com"))
        // 这两条是这个测试的重点：`ps` 能看到参数，看不到 stdin。
        #expect(!arguments.contains("-N"))
        #expect(!arguments.contains("s3cret"))
    }

    @Test("备注留空时不传 -C，交给 ssh-keygen 填 user@host")
    func omitsEmptyComment() {
        let arguments = SSHKey.arguments(for: SSHKeyOptions(comment: "   "), privateKeyPath: "/tmp/k")
        #expect(!arguments.contains("-C"))
    }

    @Test("口令回两行——ssh-keygen 会连着问两遍")
    func passphraseInputRepeatsTwice() {
        let filled = SSHKey.passphraseInput(for: SSHKeyOptions(passphrase: "pw"))
        #expect(String(decoding: filled, as: UTF8.self) == "pw\npw\n")
        // 没有口令也要回两个空行，否则 ssh-keygen 会停在提示上等输入。
        let empty = SSHKey.passphraseInput(for: SSHKeyOptions())
        #expect(String(decoding: empty, as: UTF8.self) == "\n\n")
    }

    @Test("公钥行只认 ssh-ed25519 + 合法 base64")
    func validatesPublicKeyShape() {
        let blob = Data("hello".utf8).base64EncodedString()
        #expect(SSHKey.isValidPublicKey("ssh-ed25519 \(blob) me@host"))
        #expect(SSHKey.isValidPublicKey("ssh-ed25519 \(blob)"))
        #expect(!SSHKey.isValidPublicKey("ssh-rsa \(blob) me@host"))
        #expect(!SSHKey.isValidPublicKey("ssh-ed25519 not-base64! me@host"))
        #expect(!SSHKey.isValidPublicKey(""))
    }

    @Test("从 ssh-keygen -l 的输出里只取 SHA256 指纹")
    func parsesFingerprint() {
        let listing = "256 SHA256:kbpb3Wxyz me@host (ED25519)\n"
        #expect(SSHKey.fingerprint(fromKeygenListing: listing) == "SHA256:kbpb3Wxyz")
        #expect(SSHKey.fingerprint(fromKeygenListing: "garbage") == nil)
    }
}

@Suite("SSH 密钥：工作区状态")
struct SSHKeyWorkspaceTests {
    @Test("默认参数可用，预览就是 ~/.ssh/id_ed25519")
    func defaultsAreUsable() {
        let subject = SSHKeyWorkspace()
        #expect(subject.canInstall)
        #expect(subject.validationMessage == nil)
        #expect(subject.previewPath == "~/.ssh/id_ed25519")
    }

    @Test("文件名不合法时给说法并禁用按钮")
    func invalidNameDisablesInstall() {
        var subject = SSHKeyWorkspace()
        subject.options.fileName = "a/b"
        #expect(!subject.canInstall)
        #expect(subject.validationMessage != nil)
    }

    @Test("失败会清掉上一次的成功结果，界面不会拿旧公钥骗人")
    func failureClearsStaleResult() {
        var subject = SSHKeyWorkspace()
        subject.begin()
        #expect(subject.isInstalling)

        subject.finish(Self.installation())
        #expect(subject.installation != nil)

        subject.fail("磁盘满了")
        #expect(!subject.isInstalling)
        #expect(subject.installation == nil)
        #expect(subject.errorMessage == "磁盘满了")
    }

    @Test("生成中不能再点，避免写出两把同名密钥")
    func cannotInstallWhileInstalling() {
        var subject = SSHKeyWorkspace()
        subject.begin()
        #expect(!subject.canInstall)
    }

    @Test("刚生成完的那把挡住重复点击；换个文件名就放行")
    func blocksDuplicateInstallForSamePath() {
        var subject = SSHKeyWorkspace()
        let paths = try! SSHKeyPaths(options: subject.options)
        subject.begin()
        subject.finish(SSHKeyInstallation(
            pair: SSHKeyPair(
                privateKeyPath: paths.privateKey.path,
                publicKeyPath: paths.publicKey.path,
                publicKey: "ssh-ed25519 aGVsbG8= test",
                fingerprint: nil
            ),
            notes: [],
            didAddToAgent: false,
            didUpdateConfig: false
        ))

        #expect(subject.alreadyInstalled)
        #expect(!subject.canInstall)

        subject.options.fileName = "another"
        #expect(!subject.alreadyInstalled)
        #expect(subject.canInstall)
    }

    fileprivate static func installation() -> SSHKeyInstallation {
        SSHKeyInstallation(
            pair: SSHKeyPair(
                privateKeyPath: "/tmp/k",
                publicKeyPath: "/tmp/k.pub",
                publicKey: "ssh-ed25519 aGVsbG8= test",
                fingerprint: "SHA256:test"
            ),
            notes: [],
            didAddToAgent: false,
            didUpdateConfig: false
        )
    }
}

// MARK: - 模型编排

/// 假安装器：只决定「成功」还是「失败」，不碰磁盘。
private struct StubSSHKeyInstaller: SSHKeyInstalling {
    let result: Result<SSHKeyInstallation, SSHKeyError>

    func install(options: SSHKeyOptions) throws -> SSHKeyInstallation {
        try result.get()
    }
}

@Suite("SSH 密钥：模型编排")
struct SSHKeyModelTests {
    @MainActor
    @Test("成功后结果落到工作区，失败则留下原因、清掉旧结果")
    func modelStoresOutcome() async throws {
        let installation = SSHKeyWorkspaceTests.installation()
        let success = ToolboxModel(sshKeyInstaller: StubSSHKeyInstaller(result: .success(installation)))
        success.generateSSHKey()
        try await waitUntil { !success.sshKey.isInstalling }
        #expect(success.sshKey.installation == installation)
        #expect(success.sshKey.errorMessage == nil)

        let failure = ToolboxModel(sshKeyInstaller: StubSSHKeyInstaller(result: .failure(.targetExists("~/.ssh/id_ed25519"))))
        failure.generateSSHKey()
        try await waitUntil { !failure.sshKey.isInstalling }
        #expect(failure.sshKey.installation == nil)
        #expect(failure.sshKey.errorMessage == SSHKeyError.targetExists("~/.ssh/id_ed25519").localizedDescription)
    }

    @MainActor
    @Test("参数不合法时当场报错，不惊动安装器、也不闪一下「生成中」")
    func invalidOptionsFailImmediately() {
        let model = ToolboxModel(
            sshKeyInstaller: StubSSHKeyInstaller(result: .success(SSHKeyWorkspaceTests.installation()))
        )
        model.setSSHKeyFileName("a/b")
        model.generateSSHKey()
        // 同步就结束了：没有起后台任务。
        #expect(!model.sshKey.isInstalling)
        #expect(model.sshKey.installation == nil)
        #expect(model.sshKey.errorMessage != nil)
    }

    /// 等后台任务落地。模型没有暴露回调，用轮询是最小侵入的做法。
    @MainActor
    private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { throw WaitTimeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private struct WaitTimeout: Error {}
}
