import SwiftUI

/// 鍵盤叫起主 app 後的專用畫面：主 app 此時只是「替鍵盤開麥克風」，不給麥克風按鈕，
/// 避免使用者在這裡點聽寫（真機回報：會想點，而且點了會出事）。
struct KeyboardSessionScreen: View {
    @ObservedObject var host: KeyboardVoiceHost
    private static let isPad = UIDevice.current.userInterfaceIdiom == .pad

    var body: some View {
        ZStack {
            Aurora.Backdrop()
            GeometryReader { proxy in
                let layout = DictationLayout(width: proxy.size.width)
                ScrollView {
                    if host.phase == .recording || host.phase == .finishing {
                        VStack(spacing: 18) {
                            returnActions
                            Spacer(minLength: 8)
                            HStack(spacing: 12) {
                                sessionFlower(size: 64)
                                Text(title).font(.headline)
                            }
                            sessionControls
                        }
                        .padding(.vertical, 20)
                        .frame(maxWidth: 520)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    } else if layout.split {
                        HStack(spacing: layout.gap) {
                            VStack(spacing: 22) { sessionStatus }
                                .frame(width: layout.controlsWidth)
                            VStack(spacing: 20) {
                                returnActions
                                Divider()
                                sessionControls
                            }
                            .frame(maxWidth: 520)
                        }
                        .frame(width: layout.contentWidth)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    } else {
                        VStack(spacing: 22) {
                            Spacer(minLength: 24)
                            sessionStatus
                            returnActions
                            Spacer()
                            sessionControls.padding(.bottom, 28)
                        }
                        .frame(maxWidth: 520)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .accessibilityIdentifier("keyboardSessionScreen")
    }

    @ViewBuilder
    private var sessionStatus: some View {
        sessionFlower(size: 176)
        VStack(spacing: 8) {
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
    }

    @ViewBuilder
    private var returnActions: some View {
        if host.returnTarget != nil && host.lastError == nil && !host.returnFailed {
            Button {
                TapPulse.shared.fire()
                host.returnNow()
            } label: {
                Label(returnTitle, systemImage: "arrow.uturn.backward")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .auroraProminentButton()
            .tint(Aurora.royalBlue)
            .padding(.horizontal, 32)
        }

        if host.lastError == nil && host.isActive {
            returnAppChips
        }

        // iOS 26.4 起沒有公開 API 能自動跳回原 App（Apple DTS 明確回覆；Wispr Flow 也改成手動）。
        // iPad（11-13 實測）：關掉自己的視窗會連麥克風一起被系統收掉、回到主畫面；縮視窗也沒有公開 API。
        // 能做的是講清楚 iPad 的回法，並教桌面模式把這個視窗縮小放旁邊（系統會記住大小）。
        if Self.isPad {
            Label("點左上角「◀︎」回到剛剛的 App，或直接點一下那個 App 的視窗；再點鍵盤上的錄音鍵說話", systemImage: "arrow.up.left")
                .font(.footnote)
                .foregroundStyle(Aurora.royalBlue)
                .padding(.horizontal, 24)
                .multilineTextAlignment(.center)
            Label("桌面模式小技巧：把這個視窗縮小放在旁邊（拖右下角），之後叫起麥克風只會跳出小視窗，原本的 App 一直看得到。", systemImage: "macwindow")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
                .multilineTextAlignment(.center)
        } else {
            Label(host.returnTarget == nil || host.returnFailed
                  ? "點左上角「◀︎」或從螢幕最下方往右滑，回到剛剛的 App；再點鍵盤上的錄音鍵說話"
                  : "也可以點左上角「◀︎」或從螢幕最下方往右滑回去，再點錄音鍵說話", systemImage: "arrow.up.left")
                .font(.footnote)
                .foregroundStyle(Aurora.royalBlue)
                .padding(.horizontal, 24)
                .multilineTextAlignment(.center)
        }
    }

    private var sessionControls: some View {
        VStack(spacing: 10) {
            if let ends = host.idleEndsAt {
                Text("閒置 \(max(1, Int(ceil(ends.timeIntervalSinceNow / 60)))) 分鐘後自動關麥克風")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if host.idleTimeout < VoiceBridge.extendedIdleTimeout && host.isActive {
                Button("這次延長至 10 分鐘") { TapPulse.shared.fire(); host.extendIdleSession() }
                    .font(.subheadline.weight(.medium))
                    .auroraGlassButton()
            }
            Button("結束鍵盤語音") { TapPulse.shared.fire(); host.endSession() }
                .font(.subheadline.weight(.medium))
                .auroraGlassButton()
        }
    }

    private var returnTitle: String {
        if let app = ReturnApps.app(for: host.returnTarget) { return String(localized: "回到 \(app.name)") }
        return String(localized: "回到剛剛的 app")
    }

    /// Hex 的 jump bar：常用 App 一排，點一下跳過去，並記住下次開麥克風自動回到那裡。
    private var returnAppChips: some View {
        let selected = ReturnApps.selectedID
        return VStack(spacing: 10) {
            if host.returnFailed, let app = ReturnApps.app(for: host.returnTarget) {
                Text("沒能自動回到 \(app.name)（可能沒裝這個 App）")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Aurora.royalBlue)
                    .multilineTextAlignment(.center)
            }
            Text(selected == nil
                 ? String(localized: "要回到哪個 App？點一下就跳過去，之後開麥克風會自動回到那裡")
                 : String(localized: "開麥克風後會自動回到選中的 App；點別的就換"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(ReturnApps.quick) { app in
                    let isOn = app.id == selected
                    Button {
                        TapPulse.shared.fire()
                        host.jump(to: app)
                    } label: {
                        Text(app.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(isOn ? Aurora.royalBlue : .primary)
                            .background(isOn ? Aurora.royalBlue.opacity(0.16) : Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("returnAppChip-\(app.id)")
                }
            }
        }
        .padding(.horizontal, 24)
    }

    // 主 App 只替鍵盤開麥克風，花朵在這一頁僅表示音量，不觸發第二次聽寫。
    private func sessionFlower(size: CGFloat) -> some View {
        LiveBloom(listening: host.phase == .recording, level: { [host] in host.liveLevel() })
            .frame(width: size, height: size)
    }

    private var title: String {
        if let error = host.lastError { return error }
        switch host.phase {
        case .recording: return String(localized: "鍵盤正在聽")
        case .finishing: return String(localized: "整理中…")
        default: return String(localized: "鍵盤語音已開啟")
        }
    }

    private var detail: String {
        if host.lastError != nil { return String(localized: "修好後回到鍵盤，再點一次錄音鍵。") }
        return String(localized: "麥克風由 UTUVO Type 替鍵盤開著，你不用在這裡操作。")
    }
}
