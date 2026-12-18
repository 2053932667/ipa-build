import SwiftUI
import UniformTypeIdentifiers

// MARK: - 根视图

struct RootView: View {
    @ObservedObject var model: AppModel
    @State private var showTerminal = false

    var body: some View {
        TabView {
            ConnectView(model: model, showTerminal: $showTerminal)
                .tabItem { Label("连接", systemImage: "wifi.router") }

            InstallView(model: model)
                .tabItem { Label("安装", systemImage: "square.and.arrow.down.on.square") }

            CommandView(model: model)
                .tabItem { Label("命令", systemImage: "terminal") }

            SettingsView(model: model)
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .sheet(isPresented: $showTerminal) {
            TerminalView(model: model)
        }
        .onChange(of: model.settings) { value in
            SettingsStore.save(value)
        }
    }
}

// MARK: - 连接页

struct ConnectView: View {
    @ObservedObject var model: AppModel
    @Binding var showTerminal: Bool
    @State private var showHelp = false

    private var indicatorColor: Color {
        switch model.state {
        case .idle: return .secondary
        case .connecting: return .orange
        case .connected: return .green
        case .failed: return .red
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("设备") {
                    TextField("IP 或主机名，例如 192.168.1.100", text: $model.settings.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Text("端口")
                        Spacer()
                        TextField("5555", text: $model.settings.port)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 120)
                    }
                    SecureField("shell 验证密码（车机需要时填写）", text: $model.shellPassword)
                    HStack {
                        Circle().fill(indicatorColor).frame(width: 8, height: 8)
                        Text(model.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                        if model.isBusy { ProgressView() }
                    }
                    if model.isConnected {
                        Button(role: .destructive) {
                            model.disconnect()
                        } label: {
                            Text("断开连接")
                        }
                        Button {
                            showTerminal = true
                        } label: {
                            Label("打开全屏终端", systemImage: "terminal")
                        }
                    } else {
                        Button {
                            Keyboard.dismiss()
                            Task { await model.connect() }
                        } label: {
                            Label("连接设备", systemImage: "bolt.horizontal")
                        }
                        .disabled(model.isBusy)
                    }
                }

                Section("无线调试（配对码）") {
                    Toggle("TLS 通道（Android 11+ 无线调试）", isOn: $model.settings.useTls)
                    HStack {
                        Text("配对端口")
                        Spacer()
                        TextField("例如 37123", text: $model.settings.pairPort)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 140)
                    }
                    Text("配对端口在设备「使用配对码配对设备」弹窗里，和主页「IP 地址和端口」不是同一个。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("配对码")
                        Spacer()
                        TextField("6 位数字", text: $model.pairCode)
                            .keyboardType(.numberPad)
                            .textInputAutocapitalization(.never)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 140)
                    }
                    Button {
                        Keyboard.dismiss()
                        Task { await model.pair() }
                    } label: {
                        Label("开始配对", systemImage: "link.badge.plus")
                    }
                    .disabled(model.isBusy)
                    if model.isBusy {
                        Button("取消配对", role: .destructive) {
                            model.cancelPair()
                        }
                    }
                    if !model.pairing.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if model.isBusy { ProgressView().controlSize(.mini) }
                            Text(model.pairing)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("设备端：设置 → 开发者选项 → 无线调试 → 使用配对码配对设备。配对成功后，把上一页显示的「IP 和端口」填到上面的端口里再连接。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.isConnected, model.settings.ezMode {
                    Section("EZ-60 车机安装限制") {
                        HStack {
                            Text("当前状态")
                            Spacer()
                            Text(model.restriction.title)
                                .foregroundStyle(model.restriction == .open ? Color.green : Color.orange)
                        }
                        HStack {
                            Button("解除限制") {
                                Task { await model.toggleRestriction(open: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            Spacer()
                            Button("恢复限制") {
                                Task { await model.toggleRestriction(open: false) }
                            }
                            .buttonStyle(.bordered)
                            Spacer()
                            Button("刷新") {
                                Task { await model.refreshRestriction() }
                            }
                            .buttonStyle(.bordered)
                        }
                        Text("对应属性 vecentek.model：1 = 允许安装，0 = 受限。setprop 为运行时属性，车机重启后可能复位。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("连接日志") {
                    if model.log.lines.isEmpty {
                        Text("暂无日志").foregroundStyle(.secondary).font(.footnote)
                    } else {
                        ForEach(model.log.lines.suffix(60)) { line in
                            Text(line.text)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(line.isError ? Color.red : Color.primary)
                        }
                    }
                    Button("清空日志") { model.log.clear() }
                }

                Section {
                    Button {
                        showHelp = true
                    } label: {
                        Label("连接方式说明", systemImage: "questionmark.circle")
                    }
                }

                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(AppInfo.versionText)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { Keyboard.dismiss() }
                }
            }
            .navigationTitle("无线 ADB 管理器")
            .sheet(isPresented: $showHelp) {
                ConnectHelpView()
            }
        }
    }
}

struct ConnectHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("直连（默认）") {
                    Text("设备需已开放网络的 adb 端口（车机通常是 5555）。首次连接会在设备上弹出「允许 USB 调试」，点允许并勾选「一律允许」即可。")
                }
                Section("车机（EZ-60 类）") {
                    Text("1. 进入车机工程模式打开 adb 网络调试；\n2. 连接页填 IP + 端口；\n3. 若 shell 提示 please input verify password，填写密码后所有命令会自动复用这条已认证会话；\n4. 设置里打开「EZ-60 模式」后，安装前会强制检查安装限制。")
                }
                Section("配对码配对（无线调试）") {
                    Text("1. 设备打开「开发者选项 → 无线调试」；\n2. 点「使用配对码配对设备」，记下 6 位配对码和配对端口；\n3. 在本应用连接页填入同一 IP、配对端口与配对码，点「开始配对」；\n4. 配对成功后，把无线调试页面上显示的「IP 地址和端口」填到连接页端口，再点「连接设备」。\n\n本应用内置了 TLS 1.3、SPAKE2（Ed25519）与 AES-128-GCM 的全套实现，配对与连接都在 App 内完成，不需要电脑。")
                }
                Section("老设备（adb tcpip 5555）") {
                    Text("若设备是通过 adb tcpip 5555 开放的老式明文端口（车机、老手机常见），保持「TLS 通道」关闭即可，与 Android 版行为一致。")
                }
                Section("安全") {
                    Text("密码只保存在本机 Keychain（仅本机、解锁后可用）；日志会对密码、IP、端口打码；ADB 私钥保存在 Keychain，可在设置页重置。")
                }
            }
            .navigationTitle("说明")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("好") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 安装页

struct InstallView: View {
    @ObservedObject var model: AppModel
    @State private var pickedFile: URL?
    @State private var verifyOnly = false
    @State private var showPicker = false
    @State private var errorText: String?

    private var apkType: UTType {
        UTType(filenameExtension: "apk") ?? .data
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("安装包") {
                    Button {
                        showPicker = true
                    } label: {
                        Label(pickedFile?.lastPathComponent ?? "选择本地 APK", systemImage: "doc.badge.plus")
                    }
                    if let file = pickedFile {
                        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
                        if let size = attributes?[.size] as? NSNumber {
                            Text("\(size.intValue / 1024) KB")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle("仅投送到 /data/local/tmp（不安装）", isOn: $verifyOnly)
                }

                Section("执行") {
                    Button {
                        start()
                    } label: {
                        Label(verifyOnly ? "开始投送" : "开始安装", systemImage: "arrow.up.circle")
                    }
                    .disabled(pickedFile == nil || !model.isConnected || model.isBusy)

                    if model.isBusy {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: model.installProgress)
                            Text(model.installStep?.rawValue ?? "处理中…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let report = model.lastReport {
                        Text(report.installed ? "✅ 安装成功" : "⚠️ 未安装成功")
                            .font(.subheadline.bold())
                            .foregroundStyle(report.installed ? Color.green : Color.orange)
                        Text(report.output.isEmpty ? "（无输出）" : report.output)
                            .font(.system(.caption, design: .monospaced))
                    }

                    if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("流水线") {
                    Text("选择 APK → 推送 /data/local/tmp/install_tmp.apk → 校验大小与 SHA-256 →（EZ-60 模式）检查安装限制 → pm install -r -t → 成功后清理临时文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { Keyboard.dismiss() }
                }
            }
            .navigationTitle("安装")
            .fileImporter(isPresented: $showPicker,
                          allowedContentTypes: [apkType, .data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        pickedFile = try model.stage(url)
                        errorText = nil
                    } catch {
                        errorText = "无法读取所选文件：\(error.localizedDescription)"
                    }
                case .failure(let error):
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func start() {
        guard let pickedFile else { return }
        Task { await model.install(apk: pickedFile, verifyOnly: verifyOnly) }
    }
}

// MARK: - 命令页

struct CommandView: View {
    @ObservedObject var model: AppModel
    @State private var command = ""

    private let presets = [
        "getprop ro.product.model",
        "getprop vecentek.model",
        "pm list packages -3",
        "df -h /data",
        "dumpsys battery"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("输入 shell 命令", text: $command)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { submit() }
                    Button("执行") { submit() }
                        .disabled(!model.isConnected || model.isBusy || command.isEmpty)
                }
                .padding(12)

                ScrollView {
                    Text(model.commandOutput.isEmpty ? "连接设备后可执行命令" : model.commandOutput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .textSelection(.enabled)
                }
                .background(Color(.secondarySystemBackground))
                .scrollDismissesKeyboard(.immediately)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(presets, id: \.self) { preset in
                            Button(preset) {
                                command = preset
                                submit()
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .disabled(!model.isConnected || model.isBusy)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }

                HStack {
                    Text(model.isConnected ? "已连接" : "未连接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空输出") { model.commandOutput = "" }
                        .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { Keyboard.dismiss() }
                }
            }
            .navigationTitle("ADB 命令")
        }
    }

    private func submit() {
        let text = command
        command = ""
        Task { await model.runCommand(text) }
    }
}

// MARK: - 终端

struct TerminalView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.terminalText.isEmpty ? "正在打开 shell…" : model.terminalText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .id("bottom")
                    }
                    .background(Color.black)
                    .scrollDismissesKeyboard(.immediately)
                    .onChange(of: model.terminalText) { _ in
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }

                HStack {
                    TextField("输入后回车发送", text: $input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        .focused($focused)
                        .onSubmit { send() }
                    Button("发送") { send() }
                }
                .padding(10)
                .background(Color(.secondarySystemBackground))
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { Keyboard.dismiss() }
                }
            }
            .navigationTitle("终端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        model.closeTerminal()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Ctrl-C") {
                        Task { await model.sendTerminal("\u{03}") }
                    }
                }
            }
            .task {
                await model.openTerminal()
                focused = true
            }
        }
    }

    private func send() {
        let text = input + "\n"
        input = ""
        Task { await model.sendTerminal(text) }
    }
}

// MARK: - 设置页

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var showResetConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("车机") {
                    Toggle("EZ-60 模式（读写 vecentek.model 安装限制）", isOn: $model.settings.ezMode)
                }
                Section("安装") {
                    Toggle("安装成功后清理临时文件", isOn: $model.settings.autoClean)
                }
                Section("安全") {
                    Toggle("记住 shell 验证密码（Keychain）", isOn: $model.settings.rememberPassword)
                    Button("重置 ADB 密钥") { showResetConfirm = true }
                        .foregroundStyle(.red)
                    Text("重置后设备会重新弹出授权请求。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("关于") {
                    LabeledContent("版本", value: "1.3.0 (4)")
                    LabeledContent("Bundle", value: "online.nohao.wirelessadb")
                    Text("对标 Android 版「无线 ADB 管理器」1.3.0-test 的 iOS 实现：ADB 协议栈、shell v2、sync 推送、安装流水线与车机安装限制。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { Keyboard.dismiss() }
                }
            }
            .navigationTitle("设置")
            .confirmationDialog("确定重置 ADB 密钥？", isPresented: $showResetConfirm) {
                Button("重置", role: .destructive) { model.resetKey() }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

// MARK: - 版本信息

enum AppInfo {
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
