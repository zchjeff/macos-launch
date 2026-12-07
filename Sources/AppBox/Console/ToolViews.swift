import AppBoxCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 禁用智能引号的文本编辑器

/// 替代 SwiftUI `TextEditor`，显式关闭 macOS 系统级的智能引号/破折号/文本替换，
/// 确保用户输入的 `"` 不会被转换为 `"` `"`。
struct RawTextEditor: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView.scrollableTextView()
        textView.hasVerticalScroller = true
        textView.hasHorizontalScroller = false
        textView.autohidesScrollers = true
        textView.drawsBackground = false

        guard let tv = textView.documentView as? NSTextView else { return textView }
        tv.delegate = context.coordinator
        tv.font = font
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = NSSize(width: 5, height: 8)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        return textView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let tv = nsView.documentView as? NSTextView else { return }
        if tv.string != text {
            tv.string = text
        }
        tv.font = font
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            text.wrappedValue = tv.string
        }
    }
}

/// 工具工作区的外壳：按窗口宽度决定「输入 / 输出」是左右并排还是上下堆叠。
///
/// 用 `ViewThatFits` 而不是读宽度做判断：左右布局里两个编辑区都设了**最小可读宽度**，
/// 放不下时 `ViewThatFits` 会自动挑下一个候选。这样"多窄算窄"的阈值由内容的实际
/// 需求说话，不必在代码里钉一个和字体、边距都会脱节的魔数。
struct ToolWorkspaceFrame<Input: View, Output: View>: View {
    @ViewBuilder var input: () -> Input
    @ViewBuilder var output: () -> Output

    /// 并排时每一侧至少要有这么宽，否则 JSON 的长行会挤成一团。
    private static var minimumSideWidth: CGFloat { 260 }
    /// 堆叠时每一侧至少要有这么高，否则两栏都看不见内容。
    private static var minimumStackHeight: CGFloat { 140 }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                input()
                    .frame(minWidth: Self.minimumSideWidth, maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .topLeading)
                Divider()
                output()
                    .frame(minWidth: Self.minimumSideWidth, maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .topLeading)
            }

            VStack(spacing: 12) {
                input()
                    .frame(maxWidth: .infinity, minHeight: Self.minimumStackHeight, maxHeight: .infinity,
                           alignment: .topLeading)
                Divider()
                output()
                    .frame(maxWidth: .infinity, minHeight: Self.minimumStackHeight, maxHeight: .infinity,
                           alignment: .topLeading)
            }
        }
        .padding(12)
    }
}

/// 「输入 / 输出」两栏各自的标题条。
struct ToolPane<Accessory: View, Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                accessory()
            }
            content()
        }
    }
}

/// 可手动输入的数字字段：文本框 + 上下箭头共享同一个值。
///
/// 不直接用 `TextField(value:format:)` 配一个会夹范围的 setter：那样一敲第一个字符
/// （比如想输 32、先敲的「3」低于下限 4）就会被夹回下限并回显到文本框，接着再敲「2」
/// 变成 42——数字被夹歪了。这里用一个 `draft` 草稿隔离「正在敲的字」与「已提交的值」：
/// 敲到合法且在范围内的数字即时生效（右侧预览/结果跟着走），越界或非法的先留着草稿，
/// 等回车/失焦再夹进范围；箭头改动则直接清草稿、写回夹好的值。
struct EditableNumberField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var suffix: String = ""

    /// 正在编辑但尚未确认的原始文本；nil 表示没有草稿，显示回落到当前值。
    @State private var draft: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            TextField("", text: draftBinding)
                .textFieldStyle(.roundedBorder)
                .frame(width: 56)
                .multilineTextAlignment(.center)
                .onSubmit(commit)
            if !suffix.isEmpty {
                Text(suffix)
                    .foregroundStyle(.secondary)
            }
            Stepper("", value: stepperBinding, in: range)
                .labelsHidden()
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { draft ?? String(value) },
            set: { newText in
                draft = newText
                // 合法且在范围内的数字即时提交，让依赖它的输出同步刷新。
                if let parsed = Int(newText), range.contains(parsed) {
                    value = parsed
                }
            }
        )
    }

    private var stepperBinding: Binding<Int> {
        Binding(
            get: { value },
            set: { newValue in
                draft = nil
                value = clamped(newValue)
            }
        )
    }

    private func commit() {
        defer { draft = nil }
        guard let text = draft, let parsed = Int(text) else { return }
        value = clamped(parsed)
    }

    private func clamped(_ input: Int) -> Int {
        min(max(input, range.lowerBound), range.upperBound)
    }
}

/// JSON 格式化 / 压缩的工作区。
struct JSONToolView: View {
    var model: ToolboxModel

    var body: some View {
        ToolWorkspaceFrame {
            ToolPane(title: "输入", systemImage: "square.and.pencil", accessory: { EmptyView() }) {
                RawTextEditor(text: jsonInput)
                    .scrollContentBackground(.hidden)
                    .background(.background.opacity(0.5), in: .rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
            }
        } output: {
            ToolPane(title: "输出", systemImage: "text.alignleft", accessory: {
                HStack(spacing: 8) {
                    indentPicker
                    Toggle("压缩", isOn: compactBinding)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                    Button("用结果替换输入") { model.adoptJSONOutput() }
                        .controlSize(.small)
                        .disabled(model.json.output == nil)
                }
            }) {
                output
            }
        }
        .navigationTitle("JSON 格式化")
    }

    private var jsonInput: Binding<String> {
        Binding(
            get: { model.json.input },
            set: { model.setJSONInput($0) }
        )
    }

    private var compactBinding: Binding<Bool> {
        Binding(
            get: { model.json.isCompact },
            set: { model.setJSONCompact($0) }
        )
    }

    private var indentPicker: some View {
        Picker("缩进", selection: indentBinding) {
            Text("2 空格").tag(JSONTool.Indent.spaces(2))
            Text("4 空格").tag(JSONTool.Indent.spaces(4))
            Text("Tab").tag(JSONTool.Indent.tab)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(model.json.isCompact)
    }

    private var indentBinding: Binding<JSONTool.Indent> {
        Binding(
            get: { model.json.indent },
            set: { model.setJSONIndent($0) }
        )
    }

    @ViewBuilder
    private var output: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure = model.json.failure {
                // 错误信息带行列号，直接可照着定位。
                Label(failure.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let text = model.json.output {
                ScrollView {
                    Text(text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(.background.opacity(0.5), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.separator, lineWidth: 0.5)
                }
            } else if model.json.failure == nil {
                placeholder("格式化结果会出现在这里")
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

/// 二维码生成的工作区。
struct QRCodeToolView: View {
    var model: ToolboxModel

    var body: some View {
        ToolWorkspaceFrame {
            ToolPane(title: "内容", systemImage: "qrcode", accessory: { EmptyView() }) {
                VStack(alignment: .leading, spacing: 8) {
                    RawTextEditor(text: qrInput, font: .systemFont(ofSize: NSFont.systemFontSize))
                        .scrollContentBackground(.hidden)
                        .background(.background.opacity(0.5), in: .rect(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.separator, lineWidth: 0.5)
                        }
                    optionsBar
                    Divider()
                    styleBar
                }
            }
        } output: {
            ToolPane(title: "预览", systemImage: "photo", accessory: {
                if let bitmap = model.qrCode.bitmap {
                    Button("导出 PNG…") { export(bitmap) }
                        .controlSize(.small)
                }
            }) {
                preview
            }
        }
        .navigationTitle("二维码生成")
    }

    private var qrInput: Binding<String> {
        Binding(
            get: { model.qrCode.input },
            set: { model.setQRCodeInput($0) }
        )
    }

    private var optionsBar: some View {
        HStack(spacing: 10) {
            Picker("纠错", selection: levelBinding) {
                Text("L").tag(QRCodeOptions.CorrectionLevel.low)
                Text("M").tag(QRCodeOptions.CorrectionLevel.medium)
                Text("Q").tag(QRCodeOptions.CorrectionLevel.quartile)
                Text("H").tag(QRCodeOptions.CorrectionLevel.high)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            EditableNumberField(title: "尺寸", value: scaleBinding, range: 1...64, suffix: "×")
                .controlSize(.small)
        }
    }

    /// 美化样式控制区：模块形状、前景/背景色、中心 Logo。
    ///
    /// 换形状或叠 Logo 会吃掉模块边界，扫码成功率下降——所以这些控件默认就是
    /// 最稳的标准样式（方块、黑白、无 Logo），用户主动改才生效。
    private var styleBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("形状", selection: shapeBinding) {
                    ForEach(QRModuleShape.allCases, id: \.self) { shape in
                        Text(shape.displayName).tag(shape)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                ColorPicker("码点", selection: foregroundBinding, supportsOpacity: false)
                    .labelsHidden()
                ColorPicker("背景", selection: backgroundBinding, supportsOpacity: false)
                    .labelsHidden()
            }

            HStack(spacing: 10) {
                Button {
                    pickLogo()
                } label: {
                    Label(model.qrCode.options.style.logoData == nil ? "Logo…" : "更换 Logo",
                          systemImage: "photo.badge.plus")
                }
                .controlSize(.small)

                if model.qrCode.options.style.logoData != nil {
                    Stepper(value: logoScaleBinding, in: 0.1...0.3, step: 0.01) {
                        Text("Logo \(Int((model.qrCode.options.style.logoScale * 100).rounded()))%")
                            .font(.caption)
                    }
                    .controlSize(.small)

                    Button("移除", action: removeLogo)
                        .controlSize(.small)
                        .buttonStyle(.link)
                } else {
                    Text("在二维码中心叠一张 Logo")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                // 只在偏离标准样式时才给「重置」，标准态下这个按钮没意义。
                if model.qrCode.options.style != .default {
                    Button("恢复默认样式", action: resetStyle)
                        .controlSize(.small)
                        .buttonStyle(.link)
                }
            }
        }
    }

    private var shapeBinding: Binding<QRModuleShape> {
        Binding(
            get: { model.qrCode.options.style.shape },
            set: { shape in
                var style = model.qrCode.options.style
                style.shape = shape
                model.setQRCodeStyle(style)
            }
        )
    }

    private var foregroundBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(model.qrCode.options.style.foreground)) },
            set: { color in
                var style = model.qrCode.options.style
                style.foreground = QRColor(color)
                model.setQRCodeStyle(style)
            }
        )
    }

    private var backgroundBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(model.qrCode.options.style.background)) },
            set: { color in
                var style = model.qrCode.options.style
                style.background = QRColor(color)
                model.setQRCodeStyle(style)
            }
        )
    }

    private var logoScaleBinding: Binding<Double> {
        Binding(
            get: { model.qrCode.options.style.logoScale },
            set: { scale in
                var style = model.qrCode.options.style
                style.logoScale = scale
                model.setQRCodeStyle(style)
            }
        )
    }

    /// 选一张本地图作为中心 Logo。读不成图像就静默忽略（不给错，用户重选即可）。
    private func pickLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .gif, .heic]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        var style = model.qrCode.options.style
        style.logoData = data
        model.setQRCodeStyle(style)
    }

    private func removeLogo() {
        var style = model.qrCode.options.style
        style.logoData = nil
        model.setQRCodeStyle(style)
    }

    private func resetStyle() {
        model.setQRCodeStyle(.default)
    }

    private var levelBinding: Binding<QRCodeOptions.CorrectionLevel> {
        Binding(
            get: { model.qrCode.options.correctionLevel },
            set: { level in
                var options = model.qrCode.options
                options.correctionLevel = level
                model.setQRCodeOptions(options)
            }
        )
    }

    private var scaleBinding: Binding<Int> {
        Binding(
            get: { model.qrCode.options.scale },
            set: { scale in
                var options = model.qrCode.options
                options.scale = scale
                model.setQRCodeOptions(options)
            }
        )
    }

    @ViewBuilder
    private var preview: some View {
        VStack(spacing: 8) {
            if let message = model.qrCode.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let bitmap = model.qrCode.bitmap, let image = NSImage(data: bitmap.pngData) {
                // 放大预览时用 `.none` 插值，模块边界保持锐利——糊了反而看不清结构。
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
                    .background(.white, in: .rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
                    // 尺寸信息放在图下面：用户调 scale 时能立刻看到实际像素。
                    .overlay(alignment: .bottom) {
                        Text("\(bitmap.pixelWidth) × \(bitmap.pixelHeight) 像素")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 2)
                    }
            } else if model.qrCode.errorMessage == nil {
                Text("输入内容后这里会显示二维码")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }

    /// 导出 PNG。
    ///
    /// 这是整个工具箱里**唯一**会写磁盘的动作，而且必须由用户点按钮触发——
    /// 工具本身不产生任何副作用，这条边界写在 ADR-0007 里。
    private func export(_ bitmap: QRCodeBitmap) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "qrcode.png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? bitmap.pngData.write(to: url, options: .atomic)
    }
}

/// WiFi 二维码的工作区。
///
/// 左栏是表单（加密方式 / SSID / 隐藏开关 / 密码 / 颜色），右栏是预览。
/// 与通用二维码不同：这里不让用户手写 `WIFI:` 文本，而是拆成字段交给 `WiFiQRCode` 拼载荷，
/// 转义与校验都在 Core 侧。密码默认遮蔽，用旁边的小眼睛切换可见——这只是视图态，不入模型。
///
/// 表单采用「标签列 + 控件列」的对齐方式：所有标签右对齐、共用同一宽度，
/// 控件落在同一条竖线上。比起把标签塞进每个控件里，扫一眼就能把字段和值对上。
struct WiFiQRCodeToolView: View {
    var model: ToolboxModel

    /// 是否明文显示密码。纯界面开关，不影响载荷，也不进 `ToolboxModel`。
    @State private var showPassword = false

    /// 标签列宽度。所有行共用，控件才会对齐。
    private static let labelWidth: CGFloat = 84

    var body: some View {
        ToolWorkspaceFrame {
            ToolPane(title: "网络", systemImage: "wifi", accessory: { EmptyView() }) {
                form
            }
        } output: {
            ToolPane(title: "预览", systemImage: "photo", accessory: { EmptyView() }) {
                preview
            }
        }
        .navigationTitle("WiFi 二维码")
    }

    // MARK: - 表单

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("加密方式") {
                Picker("", selection: encryptionBinding) {
                    ForEach(WiFiEncryption.allCases, id: \.self) { encryption in
                        Text(encryption.displayName).tag(encryption)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }

            row("网络名称") {
                ssidRow
            }

            row("密码") {
                WiFiPasswordField(
                    text: passwordBinding,
                    showPassword: $showPassword,
                    isEnabled: model.wifi.encryption != .none
                )
            }

            row("前景色") {
                WiFiHexColorField(title: "前景色", color: foregroundBinding)
            }

            row("背景色") {
                WiFiHexColorField(title: "背景色", color: backgroundBinding)
            }

            Spacer(minLength: 0)
        }
        .padding(4)
    }

    /// 一行「标签 + 控件」。标签右对齐，与参考图的表单一致。
    private func row<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: Self.labelWidth, alignment: .trailing)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// SSID 与「隐藏网络」同行；左栏窄到放不下时，勾选框落到输入框下一行。
    ///
    /// 阈值取 230：输入框至少留 140pt 才不至于只看得见两三个字，勾选框连同间距约 90pt。
    /// 放不下就让 `ViewThatFits` 换竖排，而不是把 SSID 挤到没法用。
    private var ssidRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ssidField
                hiddenToggle
            }
            .frame(minWidth: 230)

            VStack(alignment: .leading, spacing: 6) {
                ssidField
                hiddenToggle
            }
        }
    }

    private var ssidField: some View {
        TextField("WiFi 名称（SSID）", text: ssidBinding)
            .textFieldStyle(.roundedBorder)
    }

    private var hiddenToggle: some View {
        Toggle("隐藏网络", isOn: hiddenBinding)
            .toggleStyle(.checkbox)
            .fixedSize()
    }

    // MARK: - 绑定

    private var ssidBinding: Binding<String> {
        Binding(get: { model.wifi.ssid }, set: { model.setWiFiSSID($0) })
    }

    private var passwordBinding: Binding<String> {
        Binding(get: { model.wifi.password }, set: { model.setWiFiPassword($0) })
    }

    private var encryptionBinding: Binding<WiFiEncryption> {
        Binding(get: { model.wifi.encryption }, set: { model.setWiFiEncryption($0) })
    }

    private var hiddenBinding: Binding<Bool> {
        Binding(get: { model.wifi.isHidden }, set: { model.setWiFiHidden($0) })
    }

    private var foregroundBinding: Binding<QRColor> {
        colorBinding(\.foreground)
    }

    private var backgroundBinding: Binding<QRColor> {
        colorBinding(\.background)
    }

    /// 写回样式里的某一个颜色。样式改动没有连续性，`setWiFiStyle` 会立即重算。
    private func colorBinding(_ keyPath: WritableKeyPath<QRCodeStyle, QRColor>) -> Binding<QRColor> {
        Binding(
            get: { model.wifi.options.style[keyPath: keyPath] },
            set: { newColor in
                var style = model.wifi.options.style
                style[keyPath: keyPath] = newColor
                model.setWiFiStyle(style)
            }
        )
    }

    // MARK: - 预览

    @ViewBuilder
    private var preview: some View {
        VStack(spacing: 8) {
            if let message = model.wifi.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let bitmap = model.wifi.bitmap, let image = NSImage(data: bitmap.pngData) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
                    .background(.white, in: .rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }

                // 尺寸信息放在图下面：用户改颜色时能立刻看到实际像素。
                Text("\(bitmap.pixelWidth) × \(bitmap.pixelHeight) 像素")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                // 导出跟着二维码走，而不是挂在标题栏上：参考图里
                // 「看一眼码 → 存下来」是一个连续动作。
                Button {
                    export(bitmap)
                } label: {
                    Label("导出 PNG…", systemImage: "square.and.arrow.down")
                }
                .glassActionButton()
            } else if model.wifi.errorMessage == nil {
                Text("填写 WiFi 名称后，这里会显示二维码")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }

    /// 导出 PNG。与通用二维码同一规矩：只有用户点按钮才写磁盘（ADR-0007）。
    private func export(_ bitmap: QRCodeBitmap) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "wifi-qrcode.png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? bitmap.pngData.write(to: url, options: .atomic)
    }
}

/// 带「显示/隐藏」按钮的密码输入框。
///
/// 眼睛画在输入框内部右侧（参考图的位置），所以这里自己铺边框而不用
/// `.roundedBorder`——系统圆角边框没法把按钮收进去。聚焦时边框换成强调色，
/// 补上 `.plain` 输入框失去的系统焦点提示。
private struct WiFiPasswordField: View {
    @Binding var text: String
    @Binding var showPassword: Bool
    let isEnabled: Bool

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if showPassword {
                    TextField("WiFi 密码", text: $text)
                } else {
                    SecureField("WiFi 密码", text: $text)
                }
            }
            .textFieldStyle(.plain)
            .focused($isFocused)

            Button {
                showPassword.toggle()
            } label: {
                Image(systemName: showPassword ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(showPassword ? "隐藏密码" : "显示密码")
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(.background.opacity(0.5), in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isFocused ? 1 : 0.5)
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
    }

    private var borderColor: Color {
        isFocused ? .accentColor : Color(nsColor: .separatorColor)
    }
}

/// 「色块 + 可编辑 hex」的颜色输入。
///
/// 色块直接是系统 `ColorPicker`：点开有取色器与吸管，补上纯 hex 输入做不到的取色。
/// 文本框只在回车 / 失焦时提交，避免只敲了半截（如 `#00`）就把二维码刷成奇怪的颜色；
/// 非法输入回退到当前值，不在框里留一个假装生效的草稿。
private struct WiFiHexColorField: View {
    let title: String
    @Binding var color: QRColor

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            ColorPicker(title, selection: pickerBinding, supportsOpacity: false)
                .labelsHidden()
                .controlSize(.small)

            TextField("#000000", text: $draft)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .focused($isFocused)
                .accessibilityLabel("\(title)十六进制值")
                .onSubmit(commit)
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
                .onChange(of: color) { _, newColor in
                    // 拖色板时同步文本；正在打字时不抢用户的草稿。
                    if !isFocused { draft = newColor.hexString }
                }
        }
        .onAppear { draft = color.hexString }
    }

    private var pickerBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: NSColor(color)) },
            set: { color = QRColor($0) }
        )
    }

    private func commit() {
        if let parsed = QRColor(hex: draft) {
            color = parsed
        }
        // 无论成功与否都回显已生效的值：非法输入不该留在框里假装生效了。
        draft = color.hexString
    }
}

/// 随机密码的工作区。
///
/// 左栏是参数（长度、字符集、排除易混淆），右栏是生成的密码。
/// 参数改动**不**自动重生成（否则拖动长度时每挪一格密码都在跳），要用户显式点「生成密码」。
/// 密码只存在于内存，不写盘、不入配置；与其余工具同一套「纯计算、无副作用」边界（ADR-0007）。
struct PasswordToolView: View {
    var model: ToolboxModel

    var body: some View {
        ToolWorkspaceFrame {
            ToolPane(title: "参数", systemImage: "slider.horizontal.3", accessory: { EmptyView() }) {
                VStack(alignment: .leading, spacing: 10) {
                    EditableNumberField(
                        title: "长度",
                        value: lengthBinding,
                        range: PasswordGenerator.minimumLength...PasswordGenerator.maximumLength
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("小写字母 a-z", isOn: lowercaseBinding).toggleStyle(.checkbox)
                        Toggle("大写字母 A-Z", isOn: uppercaseBinding).toggleStyle(.checkbox)
                        Toggle("数字 0-9", isOn: digitsBinding).toggleStyle(.checkbox)
                        Toggle("符号", isOn: symbolsBinding).toggleStyle(.checkbox)
                    }

                    Divider()

                    Toggle("排除易混淆字符（0 O 1 l I）", isOn: excludeAmbiguousBinding)
                        .toggleStyle(.checkbox)

                    Spacer(minLength: 0)

                    HStack(spacing: 8) {
                        Button(model.password.password.isEmpty ? "生成密码" : "重新生成") {
                            model.generatePassword()
                        }
                        .keyboardShortcut(.defaultAction)
                        .glassActionButton(prominent: true)
                        .disabled(!model.password.canGenerate)

                        if !model.password.canGenerate {
                            Text("请至少选择一种字符集")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(4)
            }
        } output: {
            ToolPane(title: "密码", systemImage: "key.fill", accessory: {
                Button("复制") { copyPassword() }
                    .controlSize(.small)
                    .disabled(model.password.password.isEmpty)
            }) {
                output
            }
        }
        .navigationTitle("随机密码")
        // 首次进入给一个默认密码，免得右栏一片空白；切走再切回不覆盖已有密码。
        .onAppear { model.ensureInitialPassword() }
    }

    private var lengthBinding: Binding<Int> {
        Binding(
            get: { model.password.options.length },
            set: { model.setPasswordLength($0) }
        )
    }

    private var lowercaseBinding: Binding<Bool> {
        Binding(
            get: { model.password.options.includesLowercase },
            set: { model.setPasswordIncludesLowercase($0) }
        )
    }

    private var uppercaseBinding: Binding<Bool> {
        Binding(
            get: { model.password.options.includesUppercase },
            set: { model.setPasswordIncludesUppercase($0) }
        )
    }

    private var digitsBinding: Binding<Bool> {
        Binding(
            get: { model.password.options.includesDigits },
            set: { model.setPasswordIncludesDigits($0) }
        )
    }

    private var symbolsBinding: Binding<Bool> {
        Binding(
            get: { model.password.options.includesSymbols },
            set: { model.setPasswordIncludesSymbols($0) }
        )
    }

    private var excludeAmbiguousBinding: Binding<Bool> {
        Binding(
            get: { model.password.options.excludesAmbiguous },
            set: { model.setPasswordExcludesAmbiguous($0) }
        )
    }

    @ViewBuilder
    private var output: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = model.password.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.password.password.isEmpty {
                Text(model.password.password)
                    .font(.system(.title3, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.background.opacity(0.5), in: .rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
            } else if model.password.errorMessage == nil {
                Text("点「生成密码」，随机密码会出现在这里")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }

    /// 复制到剪贴板。这是用户显式点击才发生的动作，不算工具自身的副作用；
    /// 密码本身从不落盘、不写配置。
    private func copyPassword() {
        guard !model.password.password.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(model.password.password, forType: .string)
    }
}

/// SSH 密钥工具：在本机生成一把 ed25519 密钥并保存到用户指定的位置，
/// 然后把公钥复制到剪贴板、打开 GitHub 的「Add new SSH key」页面。
///
/// 这是工具箱里唯一会写磁盘的工具（见 ADR-0008）：写什么、写到哪里都由用户当场指定，
/// 私钥内容不经过我们的代码路径，只交给 `ssh-keygen` 与 `ssh-add`。
struct SSHKeyToolView: View {
    var model: ToolboxModel

    var body: some View {
        ToolWorkspaceFrame {
            ToolPane(title: "保存位置", systemImage: "folder", accessory: { EmptyView() }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("算法").frame(width: 40, alignment: .leading)
                        Text("ed25519（GitHub 推荐）")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)

                    HStack(spacing: 6) {
                        Text("目录").frame(width: 40, alignment: .leading)
                        TextField("~/.ssh", text: directoryBinding)
                            .textFieldStyle(.roundedBorder)
                        Button("选择…") { chooseDirectory() }
                    }

                    HStack(spacing: 6) {
                        Text("文件名").frame(width: 40, alignment: .leading)
                        TextField("id_ed25519", text: fileNameBinding)
                            .textFieldStyle(.roundedBorder)
                    }

                    Text(model.sshKey.previewPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 46)
                        .textSelection(.enabled)

                    if let message = model.sshKey.validationMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    TextField("备注（如 you@example.com，留空则用 user@host）", text: commentBinding)
                        .textFieldStyle(.roundedBorder)
                    SecureField("私钥口令（留空表示不设口令）", text: passphraseBinding)
                        .textFieldStyle(.roundedBorder)

                    Divider()

                    Toggle("加入 ssh-agent 并存入登录钥匙串", isOn: agentBinding)
                        .toggleStyle(.checkbox)
                    Toggle("写入 ~/.ssh/config（github.com）", isOn: configBinding)
                        .toggleStyle(.checkbox)

                    Spacer(minLength: 0)

                    HStack(spacing: 8) {
                        Button("生成并保存") { model.generateSSHKey() }
                            .keyboardShortcut(.defaultAction)
                            .glassActionButton(prominent: true)
                            .disabled(!model.sshKey.canInstall)

                        if model.sshKey.isInstalling {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }

                    if model.sshKey.alreadyInstalled {
                        Text("这把密钥已经生成好了。要再生成一把，换个文件名或目录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("生成成功后会自动复制公钥，并打开 GitHub 添加页。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(4)
            }
        } output: {
            ToolPane(title: "结果", systemImage: "key.horizontal", accessory: {
                Button("复制公钥") { copyPublicKey() }
                    .controlSize(.small)
                    .disabled(model.sshKey.installation == nil)
            }) {
                output
            }
        }
        .navigationTitle("SSH 密钥")
        // 生成成功就替用户把两步接上：公钥进剪贴板、浏览器停在 GitHub 的添加页。
        // 只认「结果值变化」，切工具回来不会重复开页面。
        .onChange(of: model.sshKey.installation) { _, installation in
            guard let installation else { return }
            copy(installation.pair.publicKey)
            NSWorkspace.shared.open(SSHKey.githubAddKeyURL)
        }
    }

    // MARK: - 输入

    private var directoryBinding: Binding<String> {
        Binding(
            get: { model.sshKey.options.directory },
            set: { model.setSSHKeyDirectory($0) }
        )
    }

    private var fileNameBinding: Binding<String> {
        Binding(
            get: { model.sshKey.options.fileName },
            set: { model.setSSHKeyFileName($0) }
        )
    }

    private var commentBinding: Binding<String> {
        Binding(
            get: { model.sshKey.options.comment },
            set: { model.setSSHKeyComment($0) }
        )
    }

    private var passphraseBinding: Binding<String> {
        Binding(
            get: { model.sshKey.options.passphrase },
            set: { model.setSSHKeyPassphrase($0) }
        )
    }

    private var agentBinding: Binding<Bool> {
        Binding(
            get: { model.sshKey.options.addsToAgent },
            set: { model.setSSHKeyAddsToAgent($0) }
        )
    }

    private var configBinding: Binding<Bool> {
        Binding(
            get: { model.sshKey.options.updatesSSHConfig },
            set: { model.setSSHKeyUpdatesConfig($0) }
        )
    }

    // MARK: - 结果

    @ViewBuilder
    private var output: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let message = model.sshKey.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let installation = model.sshKey.installation {
                    Text("公钥")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(installation.pair.publicKey)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.background.opacity(0.5), in: .rect(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.separator, lineWidth: 0.5)
                        }

                    if let fingerprint = installation.pair.fingerprint {
                        detail("指纹", fingerprint)
                    }
                    detail("私钥", SSHKey.abbreviate(installation.pair.privateKeyPath))
                    detail("公钥", SSHKey.abbreviate(installation.pair.publicKeyPath))

                    ForEach(installation.notes, id: \.self) { note in
                        Label(note.text, systemImage: note.isWarning ? "exclamationmark.triangle" : "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(note.isWarning ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button("打开 GitHub 添加页") { NSWorkspace.shared.open(SSHKey.githubAddKeyURL) }
                        Button("复制公钥") { copyPublicKey() }
                    }
                    .controlSize(.small)
                    .padding(.top, 2)

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("在 GitHub 页面里：Title 随便填（如这台 Mac 的名字），Key type 选 Authentication Key，Key 粘贴刚复制的公钥。")
                            .fixedSize(horizontal: false, vertical: true)
                        Text("添加完成后用下面的命令验证：")
                        Text(SSHKey.githubVerificationCommand)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if !model.sshKey.isInstalling, model.sshKey.errorMessage == nil {
                    Text("填好目录与文件名，点「生成并保存」，公钥会出现在这里。")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .padding(.top, 40)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    // MARK: - 动作

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.directoryURL = URL(
            fileURLWithPath: (model.sshKey.options.directory as NSString).expandingTildeInPath,
            isDirectory: true
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 存成 ~/… 形式：输入框里短、可读，真要跨机器复制配置时也是这个写法。
        model.setSSHKeyDirectory(SSHKey.abbreviate(url.path))
    }

    private func copyPublicKey() {
        guard let installation = model.sshKey.installation else { return }
        copy(installation.pair.publicKey)
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// 还没实现的工具：明确说清楚，而不是给一个点了没反应的空白页。
struct UnimplementedToolView: View {
    let tool: ToolIdentifier

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "hammer")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("「\(tool.displayName)」还没实现")
                .foregroundStyle(.secondary)
            Text("这一栏的位置已经留好，实现之后直接出现在这里。")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ToolIdentifier {
    /// 侧栏与标题里显示的名字。
    var displayName: String {
        switch self {
        case .jsonFormatter: "JSON 格式化"
        case .qrCode: "二维码生成"
        case .wifiQRCode: "WiFi 二维码"
        case .base64: "Base64 编解码"
        case .urlCodec: "URL 编解码"
        case .hashDigest: "哈希摘要"
        case .timestamp: "时间戳转换"
        case .textDiff: "文本对比"
        case .regexTester: "正则测试"
        case .jsonEscape: "JSON 转义"
        case .uuidGenerator: "UUID 生成"
        case .passwordGenerator: "随机密码"
        case .sshKeyGenerator: "SSH 密钥"
        case .placeholderText: "占位文本"
        }
    }

    var systemImage: String {
        switch self {
        case .jsonFormatter: "curlybraces"
        case .qrCode: "qrcode"
        case .wifiQRCode: "wifi"
        case .base64: "arrow.left.arrow.right.square"
        case .urlCodec: "link"
        case .hashDigest: "number"
        case .timestamp: "clock"
        case .textDiff: "arrow.left.and.right.text.vertical"
        case .regexTester: "textformat.abc"
        case .jsonEscape: "text.quote"
        case .uuidGenerator: "barcode"
        case .passwordGenerator: "key"
        case .sshKeyGenerator: "key.horizontal"
        case .placeholderText: "text.alignleft"
        }
    }
}

// MARK: - QRColor 与系统颜色的桥接

/// `QRColor` 是 `AppBoxCore` 里的纯分量参数；只有在这一层（AppBox）才把它翻译成
/// 系统颜色。两个方向都在这里，界面无需自己拆分量。
extension NSColor {
    convenience init(_ color: QRColor) {
        self.init(
            red: CGFloat(color.red),
            green: CGFloat(color.green),
            blue: CGFloat(color.blue),
            alpha: CGFloat(color.alpha)
        )
    }
}

extension QRColor {
    /// 从 SwiftUI `Color` 构造。先落到 sRGB 再取分量：ColorPicker 给的颜色
    /// 可能在扩展色域里，不先转换空间 `redComponent` 会直接崩溃。
    /// 取不出分量（非 RGB 色）时退化为黑。
    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB)
        guard let ns else { self = .black; return }
        self.init(
            red: Double(ns.redComponent),
            green: Double(ns.greenComponent),
            blue: Double(ns.blueComponent),
            alpha: Double(ns.alphaComponent)
        )
    }
}
