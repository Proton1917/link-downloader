import SwiftUI

struct PreferencesView: View {
    let model: Model
    @State private var draft: Settings?
    @State private var saving = false
    @State private var loginEnabled: Bool?
    @State private var loginBusy = false
    @State private var loginError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PageTitle(text: "设置")
                Spacer()
                if let draft, draft != model.settings {
                    Button("还原") { self.draft = model.settings }.buttonStyle(ActionStyle())
                    Button("保存设置") { save(draft) }.buttonStyle(ActionStyle(.primary))
                        .keyboardShortcut("s").disabled(saving || !model.connected)
                }
            }.pageWidth().padding(.vertical, 17)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    general
                    if let settings = Binding($draft) {
                        downloads(settings).disabled(!model.connected || saving)
                    }
                    HStack(spacing: 12) {
                        DownloadMark(size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Link Downloader").font(.custom("VDSerif-SemiBold", size: 17))
                            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版")
                                .font(.system(size: 12)).foregroundStyle(Palette.muted)
                        }
                        Spacer()
                        Button(model.updateTitle) { model.checkUpdates() }.buttonStyle(ActionStyle(.bordered))
                    }
                    .padding(.horizontal, 4)
                }
                .pageWidth().padding(.top, 2).padding(.bottom, 30)
            }
        }
        .onChange(of: model.settings, initial: true) { old, new in
            if draft == nil || draft == old { draft = new }
        }
        .task { await updateLogin() }
    }

    private var general: some View {
        VStack(spacing: 0) {
            row("power", "登录 Mac 时启动下载服务") {
                Toggle("登录启动", isOn: Binding(get: { loginEnabled == true }, set: { value in
                    Task { await updateLogin(value) }
                })).labelsHidden().disabled(loginEnabled == nil || loginBusy)
            }
            if let loginError {
                HStack {
                    Text(loginError).foregroundStyle(Palette.danger).font(.callout)
                    Spacer()
                    Button("重试") { Task { await updateLogin() } }.buttonStyle(ActionStyle(.bordered))
                }.padding(.bottom, 7)
            }
            Divider()
            row("bell", "下载完成或失败时通知我") {
                Toggle("下载通知", isOn: Binding(get: { model.notifications }, set: { value in
                    Task { await model.setNotifications(value) }
                })).labelsHidden()
            }
            if let settings = Binding($draft) {
                Divider()
                row("circle.lefthalf.filled", "外观") {
                    Picker("外观", selection: settings.theme) {
                        Text("跟随系统").tag("")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 217)
                }
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(.horizontal, 18).paper()
    }

    private func downloads(_ settings: Binding<Settings>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("下载偏好").font(.system(size: 14, weight: .semibold))
            VStack(spacing: 0) {
                row("folder", "默认下载目录") {
                    DestinationButton(directory: settings.downloadDir, defaultPath: "")
                        .buttonStyle(ActionStyle()).frame(maxWidth: 350, alignment: .trailing)
                }
                Divider()
                row("square.stack", "每类队列并发任务数") {
                    Stepper("\(settings.wrappedValue.maxConcurrent)", value: settings.maxConcurrent, in: 1...20)
                }
                Divider()
                row("arrow.triangle.branch", "单个文件的连接数") {
                    Stepper("\(settings.wrappedValue.connsPerTask)", value: settings.connsPerTask, in: 1...64)
                }
                Divider()
                row("arrow.clockwise", "失败后自动重试") {
                    Stepper("\(settings.wrappedValue.maxAutoRetries) 次", value: settings.maxAutoRetries, in: 0...20)
                }
                Divider()
                row("speedometer", "文件下载限速", detail: "网盘与直链，填 0 使用全速") {
                    TextField("0", value: settings.speedLimitKB, format: .number)
                        .multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("文件下载限速").frame(width: 85)
                    Text("KB/s").foregroundStyle(Palette.muted)
                }
            }
            .padding(.horizontal, 18).paper()
        }
    }

    private func row<Control: View>(_ symbol: String, _ title: String, detail: String? = nil,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 19).foregroundStyle(Palette.muted)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fixedSize(horizontal: true, vertical: false)
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted) }
            }
            Spacer(minLength: 8)
            control().monospacedDigit()
        }
        .font(.system(size: 14))
        .frame(minHeight: detail == nil ? 49 : 64)
    }

    private func updateLogin(_ enabled: Bool? = nil) async {
        loginBusy = true
        defer { loginBusy = false }
        do {
            if let enabled { try await Service.helper("login", enabled ? "enable" : "disable") }
            let data = try await Service.helper("login", "status")
            loginEnabled = try JSONDecoder().decode(Service.LoginStatus.self, from: data).enabled
            loginError = nil
        } catch { loginError = error.localizedDescription }
    }

    private func save(_ settings: Settings) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let saved: Settings = try await Service.call("saveSettings", Params(settings: settings))
                model.settings = saved
                draft = saved
            } catch { model.errorMessage = error.localizedDescription }
        }
    }
}
