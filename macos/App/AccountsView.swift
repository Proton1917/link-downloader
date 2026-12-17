import SwiftUI

struct AccountsView: View {
    let model: Model
    @State private var login: Account?
    @State private var logout: Account?
    @State private var refreshing: String?

    var body: some View {
        VStack(spacing: 0) {
            PageTitle(text: "网盘账号").pageWidth().padding(.vertical, 17)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(model.accounts) { account in
                            if account.id != model.accounts.first?.id {
                                Rectangle().fill(Palette.line).frame(height: 0.5)
                            }
                            accountRow(account)
                        }
                    }.padding(.horizontal, 20).paper()
                    Label("登录信息由本机钥匙串保护", systemImage: "lock")
                        .foregroundStyle(Palette.muted).font(.system(size: 12)).padding(.top, 15)
                }.pageWidth().padding(.top, 2).padding(.bottom, 30)
            }
        }
        .disabled(!model.connected || refreshing != nil)
        .sheet(item: $login) { LoginView(account: $0, model: model) }
        .alert("退出\(logout?.providerName ?? "")登录？", isPresented: Binding(
            get: { logout != nil }, set: { if !$0 { logout = nil } }
        ), presenting: logout) { account in
            Button("退出登录", role: .destructive) { change(account, method: "logout") }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("这会移除此设备保存的登录凭证。") }
    }

    private func accountRow(_ account: Account) -> some View {
        HStack(spacing: 15) {
            CloudMark(provider: account.provider)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(account.providerName).font(.system(size: 15, weight: .semibold))
                    if account.expired {
                        Text("登录已过期").foregroundStyle(Palette.accent)
                    } else if account.loggedIn {
                        Text(account.nickname.isEmpty ? "已登录" : account.nickname).foregroundStyle(Palette.success)
                        if !account.vip.isEmpty { Text(account.vip).foregroundStyle(Palette.muted) }
                    }
                }.lineLimit(1)
                Text(account.note).font(.system(size: 13)).foregroundStyle(Palette.muted)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if account.loggedIn {
                if refreshing == account.id {
                    ProgressView().controlSize(.small)
                } else {
                    Button { change(account, method: "refreshAccount") } label: {
                        Label("刷新账号", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }.buttonStyle(ActionStyle()).help("刷新账号")
                }
                Button("退出登录") { logout = account }.buttonStyle(ActionStyle())
            }
            if account.canLogin && (!account.loggedIn || account.expired) {
                Button(account.provider == "pikpak" ? "授权登录" : "扫码登录") { login = account }
                    .fixedSize().buttonStyle(ActionStyle(.bordered))
            }
        }.padding(.vertical, 19)
    }

    private func change(_ account: Account, method: String) {
        refreshing = account.id
        Task {
            defer { refreshing = nil }
            do {
                try await Service.execute(method, Params(provider: account.provider, force: true))
                model.accounts = try await Service.call("accounts")
            } catch { model.errorMessage = error.localizedDescription }
        }
    }
}

private func embeddedImage(_ value: String) -> NSImage? {
    guard let encoded = value.split(separator: ",").last,
          let bytes = Data(base64Encoded: String(encoded)) else { return nil }
    return NSImage(data: bytes)
}

private struct LoginView: View {
    let account: Account
    let model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var qr: QRLogin?
    @State private var status = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 18) {
            Text("登录\(account.providerName)").font(.system(size: 21, weight: .semibold))
            if let error {
                Text(error).foregroundStyle(Palette.danger)
                Button("重新获取") { attempt += 1 }.buttonStyle(ActionStyle(.primary))
            } else if let qr {
                if let image = embeddedImage(qr.image) {
                    Image(nsImage: image).interpolation(.none).resizable().scaledToFit().frame(width: 230, height: 230)
                        .padding(8).background(.white, in: .rect(cornerRadius: 14))
                }
                Text(qr.hint)
                if let link = qr.link, let url = URL(string: link), url.scheme == "https" {
                    Link("在浏览器中登录", destination: url)
                }
                if let link = qr.link2, let url = URL(string: link), url.scheme == "https" {
                    Link("备用登录地址", destination: url)
                }
                Text(status).foregroundStyle(.secondary)
            } else {
                ProgressView("正在获取登录信息")
            }
            Button("关闭") { dismiss() }.buttonStyle(ActionStyle(.bordered)).keyboardShortcut(.cancelAction)
        }
        .padding(28).frame(width: 400).multilineTextAlignment(.center).background(Palette.canvas)
        .task(id: attempt) {
            qr = nil
            error = nil
            status = "等待登录"
            do {
                let session: QRLogin = try await Service.call("startQR", Params(provider: account.provider))
                try Task.checkCancellation()
                qr = session
                while true {
                    try await Task.sleep(for: .seconds(2))
                    let poll: QRState = try await Service.call("pollQR", Params(provider: account.provider, qrId: session.id))
                    if poll.state == "confirmed" {
                        model.accounts = try await Service.call("accounts")
                        dismiss()
                        return
                    }
                    try Task.checkCancellation()
                    switch poll.state {
                    case "waiting": continue
                    case "scanned": status = "已扫码，请在手机上确认"
                    case "expired": throw ServiceError("登录已过期")
                    default: throw ServiceError(poll.message ?? "登录已取消")
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct CaptchaView: View {
    let model: Model
    let challenge: Captcha
    @State private var code = ""
    @State private var busy = false

    var body: some View {
        VStack(spacing: 14) {
            Text(challenge.prompt).font(.headline)
            if let image = embeddedImage(challenge.image) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 110)
            }
            TextField("验证码", text: $code).textFieldStyle(.roundedBorder)
            HStack {
                Button("取消") { answer("cancelCaptcha") }
                Button("换一张") { answer("refreshCaptcha") }
                Spacer()
                Button("提交") { answer("submitCaptcha") }.keyboardShortcut(.defaultAction).disabled(code.isEmpty)
            }
        }
        .disabled(busy).padding(24).frame(width: 360)
    }

    private func answer(_ method: String) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Service.execute(method, Params(id: challenge.id, code: code))
            } catch { model.errorMessage = error.localizedDescription }
            await model.loadCaptcha()
        }
    }
}
