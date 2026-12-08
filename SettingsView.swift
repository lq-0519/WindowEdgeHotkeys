import SwiftUI
import AppKit
import Carbon
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject private var prefs = HotKeyPreferences.shared
    @ObservedObject private var loginItem = LoginItemManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("快捷键设置")
                    .font(.headline)
                ForEach(HotKeyAction.allCases, id: \.self) { action in
                    HotKeyRow(action: action, prefs: prefs)
                }
                Divider()
                DesignatedDisplaySetting(prefs: prefs)
                MarginSetting(prefs: prefs)
                Divider()
                AppLayoutRulesSetting(prefs: prefs) // 在通用显示器设置下管理每个应用在各屏幕上的四边留白。
                Divider() // 分开窗口布局和程序坞策略。
                DockAutomationSetting(prefs: prefs)
                Divider()
                ExcludedAppsSetting(prefs: prefs)
                Divider()
                AlwaysFullscreenAppsSetting(prefs: prefs)
                Divider()
                LoginItemSetting(loginItem: loginItem)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // 与设置窗口最小内容尺寸一致，允许上下缩小窗口并通过滚动访问全部设置。
        .frame(minWidth: 520, minHeight: 420)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            prefs.recordingAction = nil
        }
    }
}

/// 程序坞位置和自动隐藏的设置入口，同时显示规则、实际结果和授权失败时的恢复操作。
private struct DockAutomationSetting: View {
    /// 共享持久化开关；两个策略可以独立启停，关闭后均保留当前程序坞状态。
    @ObservedObject var prefs: HotKeyPreferences
    /// 展示菜单栏后台控制器的实时结果，设置窗口本身不创建额外监听。
    @ObservedObject private var controller = DockPositionController.shared

    /// 开关即时生效；失败时才显示重试和相应的系统权限入口。
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("根据开合盖和屏幕镜像自动调整程序坞位置", isOn: Binding( // 沿用原有位置开关和已保存的选择。
                get: { prefs.automaticallyPositionsDock },
                set: { prefs.updateAutomaticallyPositionsDock($0) }
            ))
            Text("合盖连接外接屏，或内建屏与外接屏镜像时，程序坞放左侧。其他情况放底部。") // 标明触发靠左的两种场景。
                .font(.caption)
                .foregroundColor(.secondary)
            Toggle("根据外接显示器自动隐藏程序坞", isOn: Binding(
                get: { prefs.automaticallyControlsDockAutohide },
                set: { prefs.updateAutomaticallyControlsDockAutohide($0) }
            ))
            .padding(.top, 4)
            Text("断开外接屏时自动隐藏程序坞，连接时始终显示。重排当前 Space 的窗口时按所在屏匹配应用布局规则，跳过排除名单。") // 提示自动布局保留屏幕归属及应用专属边距。
                .font(.caption)
                .foregroundColor(.secondary)
            Text(controller.statusText)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if prefs.automaticallyPositionsDock || prefs.automaticallyControlsDockAutohide,
               controller.canRetry {
                HStack {
                    if controller.needsAutomationPermission {
                        Button("打开自动化设置") { controller.openAutomationSettings() }
                    }
                    if controller.needsAccessibilityPermission {
                        Button("打开辅助功能设置") { controller.openAccessibilitySettings() }
                    }
                    Button("重试") { controller.retry() }
                }
            }
        }
    }
}

private struct DesignatedDisplaySetting: View {
    @ObservedObject var prefs: HotKeyPreferences
    @State private var screenNames: [String] = ScreenDetector.connectedScreenNames()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text("指定显示器")
                    .frame(width: 160, alignment: .leading)
                Picker(
                    "",
                    selection: Binding(
                        get: { prefs.designatedDisplayName },
                        set: { prefs.updateDesignatedDisplayName($0) }
                    )
                ) {
                    ForEach(pickerOptions, id: \.self) { name in
                        Text(displayLabel(for: name)).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                Button("刷新") {
                    screenNames = ScreenDetector.connectedScreenNames()
                }
            }
            Text("未指定应用专属布局时，普通窗口在此屏按下方比例留白，在其他屏铺满可用区域。") // 说明通用留白的生效条件。
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.leading, 172)
        }
        .onAppear { screenNames = ScreenDetector.connectedScreenNames() }
    }

    /// 已连接屏 + 已保存但当前未连接的屏（避免拔线后选中项消失）。
    private var pickerOptions: [String] {
        var names = screenNames
        let saved = prefs.designatedDisplayName
        if !saved.isEmpty, !names.contains(saved) {
            names.append(saved)
        }
        return names
    }

    private func displayLabel(for name: String) -> String {
        if !screenNames.contains(name) {
            return "\(name)（未连接）"
        }
        return name
    }
}

private struct ExcludedAppsSetting: View {
    @ObservedObject var prefs: HotKeyPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("排除的应用")
                    .frame(width: 160, alignment: .leading)
                Spacer()
                Button("添加应用…") { addApp() }
            }
            Text("自动铺满会跳过这些应用。智能布局仅在跨屏时移动窗口。最大化高度照常生效。")
                .font(.caption)
                .foregroundColor(.secondary)

            if prefs.excludedApps.isEmpty {
                Text("（未排除任何应用）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(prefs.excludedApps) { app in
                            SelectedAppRow(app: app) { // 用共用的应用行编辑排除名单。
                                prefs.removeExcludedApp(bundleID: app.bundleID)
                            }
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
        }
    }

    private func addApp() {
        for app in AppPicker.pickApplications() {
            prefs.addExcludedApp(app)
        }
    }
}

private struct AlwaysFullscreenAppsSetting: View {
    @ObservedObject var prefs: HotKeyPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("始终全屏的应用")
                    .frame(width: 160, alignment: .leading)
                Spacer()
                Button("添加应用…") { addApp() }
            }
            Text("没有匹配的应用布局规则时，这些应用铺满显示器可用区域。最大化高度仍保留窗口宽度。") // 标明专属规则的优先级。
                .font(.caption)
                .foregroundColor(.secondary)

            if prefs.alwaysFullscreenApps.isEmpty {
                Text("（未指定任何应用）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(prefs.alwaysFullscreenApps) { app in
                            SelectedAppRow(app: app) { // 用共用的应用行编辑始终全屏名单。
                                prefs.removeAlwaysFullscreenApp(bundleID: app.bundleID)
                            }
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
        }
    }

    private func addApp() {
        for app in AppPicker.pickApplications() {
            prefs.addAlwaysFullscreenApp(app)
        }
    }
}

/// 名单和共享布局编辑器共用的成员行，展示应用图标、名称及逐项移除操作。
struct SelectedAppRow: View { // 移除行为由所属名单或编辑草稿提供。
    let app: ExcludedApp
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let icon = appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
            }
            Text(app.name)
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("移除\(app.name)") // 辅助功能明确读出将移除的成员。
            .help("移除\(app.name)") // 指针停留时提示减号作用于哪个应用。
        }
        .padding(.vertical, 2)
    }

    private var appIcon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// 从「应用程序」文件夹用系统文件框选取一个或多个 .app，读出 bundleID 和显示名。
enum AppPicker { // 名单和应用布局编辑器共用系统应用选择框。
    /// 在系统面板选择一个或多个应用，返回各项的标识和展示名称，取消时返回空列表。
    static func pickApplications() -> [ExcludedApp] { // 名单和布局规则都支持一次选择多个应用。
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true // 支持用 Command 逐项多选或用 Shift 连选。
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { url in
            guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return nil }
            let name = FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
            return ExcludedApp(bundleID: bundleID, name: name)
        }
    }
}

/// 将留白方向和百分比放在同一设置区，方向变化时同步说明百分比对应的尺寸。
private struct MarginSetting: View {
    /// 共享配置源；所有控件通过更新方法保存并同步显示实际生效值。
    @ObservedObject var prefs: HotKeyPreferences

    /// 方向四选一，滑块和数字输入共用 0～90% 的范围及持久化逻辑。
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("留白方向")
                    .frame(width: 160, alignment: .leading)
                Picker("留白方向", selection: Binding(
                    get: { prefs.marginDirection },
                    set: { prefs.updateMarginDirection($0) }
                )) {
                    ForEach(MarginDirection.allCases, id: \.self) { direction in
                        Text(direction.title).tag(direction)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            HStack(spacing: 12) {
                Text("留白比例")
                    .frame(width: 160, alignment: .leading)
                Slider(value: percentBinding, in: HotKeyPreferences.marginPercentRange)
                    .accessibilityLabel("留白比例")
                TextField("留白比例", value: percentBinding, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                Text("%")
            }
            Text("占屏幕可用区域\(prefs.marginDirection.dimensionTitle)的 0～90%；0% 不留白")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.leading, 172)
        }
    }

    /// 共用绑定保证拖动滑块和输入数字走相同的范围校验，并实时更新另一控件。
    private var percentBinding: Binding<Double> {
        Binding(
            get: { prefs.marginPercent },
            set: { prefs.updateMarginPercent($0) }
        )
    }
}

private struct LoginItemSetting: View {
    @ObservedObject var loginItem: LoginItemManager

    var body: some View {
        Toggle(isOn: Binding(
            get: { loginItem.isEnabled },
            set: { loginItem.setEnabled($0) }
        )) {
            Text("开机自启动")
        }
    }
}

private struct HotKeyRow: View {
    let action: HotKeyAction
    @ObservedObject var prefs: HotKeyPreferences
    /// 录制或恢复默认遇到重复绑定时提示用户，本行仍显示上次成功保存的组合。
    @State private var showsConflict = false

    var body: some View {
        let setting = prefs.setting(for: action)
        let isRecording = prefs.recordingAction == action
        HStack(spacing: 12) {
            Text(action.title)
                .frame(width: 160, alignment: .leading)
            Text(hotKeyDisplay(setting: setting))
                .frame(minWidth: 140, alignment: .leading)
            Spacer()
            Button(isRecording ? "按下快捷键" : "录制") {
                prefs.recordingAction = isRecording ? nil : action
            }
            Button("恢复默认") {
                apply(action.defaultSetting)
            }
        }
        .background(
            KeyCaptureViewRepresentable(isRecording: isRecording) { keyCode, modifiers in
                apply(HotKeySetting(keyCode: keyCode, modifiers: modifiers))
            }
        )
        .alert("该快捷键已分配给另一个动作", isPresented: $showsConflict) {
            Button("好", role: .cancel) {}
        }
        if prefs.unavailableActions.contains(action) {
            Text("「\(action.title)」快捷键注册失败，请录制其他组合。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// 保存成功和冲突两种情况下都结束录制，让原有或新保存的全局按键重新生效。
    private func apply(_ setting: HotKeySetting) {
        let saved = prefs.update(action: action, setting: setting)
        prefs.recordingAction = nil
        showsConflict = !saved
    }
}

private struct KeyCaptureViewRepresentable: NSViewRepresentable {
    let isRecording: Bool
    var onCapture: (UInt32, UInt32) -> Void

    func makeNSView(context: Context) -> KeyCaptureView {
        let view = KeyCaptureView()
        view.onCapture = onCapture
        return view
    }

    func updateNSView(_ nsView: KeyCaptureView, context: Context) {
        nsView.isRecording = isRecording
        nsView.onCapture = onCapture
        if isRecording {
            DispatchQueue.main.async {
                guard nsView.isRecording, nsView.window?.isKeyWindow == true else { return }
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }
}

private final class KeyCaptureView: NSView {
    var onCapture: ((UInt32, UInt32) -> Void)?
    var isRecording = false

    override var acceptsFirstResponder: Bool { true }

    /// 录制时优先接收带 Command 的菜单快捷键，避免它们执行菜单动作而绕过普通按键回调。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        let modifiers = carbonModifiers(from: event.modifierFlags)
        onCapture?(UInt32(event.keyCode), modifiers)
    }
}

private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
    var modifiers: UInt32 = 0
    if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
    if flags.contains(.option) { modifiers |= UInt32(optionKey) }
    if flags.contains(.control) { modifiers |= UInt32(controlKey) }
    if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
    return modifiers
}

private func hotKeyDisplay(setting: HotKeySetting) -> String {
    let modifiers = modifierSymbols(setting.modifiers)
    let key = keyDisplayName(for: setting.keyCode)
    return modifiers + key
}

private func modifierSymbols(_ modifiers: UInt32) -> String {
    var result = ""
    if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
    if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
    if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
    if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
    return result
}

private func keyDisplayName(for keyCode: UInt32) -> String {
    switch keyCode {
    case UInt32(kVK_LeftArrow): return "←"
    case UInt32(kVK_RightArrow): return "→"
    case UInt32(kVK_UpArrow): return "↑"
    case UInt32(kVK_DownArrow): return "↓"
    case UInt32(kVK_Return): return "↩"
    case UInt32(kVK_Escape): return "⎋"
    case UInt32(kVK_Tab): return "⇥"
    case UInt32(kVK_Space): return "␣"
    case UInt32(kVK_Delete): return "⌫"
    default:
        if let name = keyCodeToString(keyCode) {
            return name.uppercased()
        }
        return "\(keyCode)"
    }
}

private func keyCodeToString(_ keyCode: UInt32) -> String? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
    guard let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = unsafeBitCast(layoutData, to: CFData.self)
    let keyLayout = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
    var deadKeyState: UInt32 = 0
    let maxLength = 4
    var chars = [UniChar](repeating: 0, count: maxLength)
    var actualLength = 0
    let error = UCKeyTranslate(
        keyLayout,
        UInt16(keyCode),
        UInt16(kUCKeyActionDisplay),
        0,
        UInt32(LMGetKbdType()),
        UInt32(kUCKeyTranslateNoDeadKeysBit),
        &deadKeyState,
        maxLength,
        &actualLength,
        &chars
    )
    guard error == noErr else { return nil }
    return String(utf16CodeUnits: chars, count: actualLength)
}
