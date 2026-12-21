import SwiftUI

struct SpeechSettingsView: View {
    @State private var installation = OfflineSpeechSynthesizer.InstallationState.checking
    @AppStorage("zhLLTtsVoice") private var voice = ZhLLVoice.narrator
    @StateObject private var preview = ReaderSpeechController(preview: true)

    var body: some View {
        List {
            Section {
                if installation.isInstalled {
                    ZhLLVoicePicker(selection: $voice)
                    NavigationLink("语速和停顿") { ZhLLPacingView() }
                    Button(preview.hasActivePlayback ? "停止试听" : "试听",
                           systemImage: preview.hasActivePlayback ? "stop.fill" : "play.fill") {
                        preview.reloadPacing()
                        preview.toggle(text: "你好，你正在试听离线朗读。小船靠岸时，天刚刚亮。", voice: voice)
                    }
                    if let error = preview.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                } else {
                    OfflineSpeechModelControls(installation: installation)
                }
            } header: {
                Text(OfflineSpeechSynthesizer.engineName)
            } footer: {
                Text("下载一次即可离线朗读，书籍正文留在设备上。英文单词和单独的「嗯」「啊」念不出，会跳过。")
            }
        }
        .navigationTitle("朗读")
        .onChange(of: voice) { _ in preview.stop() }
        .onDisappear { preview.stop() }
        .task {
            for await state in await OfflineSpeechSynthesizer.shared.installationUpdates() { installation = state }
        }
    }
}

struct ZhLLVoicePicker: View {
    @Binding var selection: ZhLLVoice

    var body: some View {
        Picker("单人朗读音色", selection: $selection) {
            ForEach(ZhLLVoice.allCases) { Text($0.name).tag($0) }
        }
    }
}

struct ZhLLPacingView: View {
    @StateObject private var preview = ReaderSpeechController(preview: true)

    var body: some View {
        Form { ZhLLPacingSections(preview: preview) { EmptyView() } }
            .navigationTitle("语速和停顿")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { preview.stop() }
    }
}

/// The owner of the preview stops it when the form closes.
struct ZhLLPacingSections<Leading: View>: View {
    @ObservedObject var preview: ReaderSpeechController
    @ViewBuilder let leading: () -> Leading
    @State private var pacing = SpeechPacing.stored()

    var body: some View {
        Section {
            leading()
            control("语速", .speed, step: 0.1)
            control("句末停顿", .sentence, step: 0.1)
            control("逗号停顿", .comma, step: 0.05)
            control("对白前停顿", .quotation, step: 0.1)
            control("换段停顿", .paragraph, step: 0.1)
        }
        Section {
            HStack(spacing: 12) {
                action(preview.hasActivePlayback ? "停止试听" : "试听",
                       icon: preview.hasActivePlayback ? "stop.fill" : "play.fill", perform: togglePreview)
                action("恢复默认", icon: "arrow.counterclockwise") { update(.init()) }
                    .disabled(pacing == .init())
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } footer: {
            if let message = preview.errorMessage { Text(message) }
        }
    }

    /// Two buttons share the row, so each needs its own style to keep its own taps.
    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
                Text(title)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(ZhLLActionStyle())
    }

    private func update(_ value: SpeechPacing) {
        pacing = value
        value.store()
        preview.reloadPacing()
    }

    private func control(_ title: String, _ field: SpeechPacing.Field, step: Double) -> some View {
        let value = pacing[keyPath: field.path]
        return Stepper("\(title)：\(field == .speed ? String(format: "%.1f", value) : String(format: "%g 秒", value))", value: Binding(
            get: { value },
            // Repeated steps would otherwise drift away from round values.
            set: {
                var next = pacing
                next[keyPath: field.path] = ($0 * 100).rounded() / 100
                update(next)
            }
        ), in: field.range, step: step)
        .accessibilityIdentifier("pacing.\(field.rawValue)")
    }

    private func togglePreview() {
        if preview.hasActivePlayback { preview.stop(); return }
        preview.reloadPacing()
        let lines: [(DialogueScript.Role, ZhLLVoice, String, Bool)] = [
            (.narration, .bazong, "小船靠岸时，天刚刚亮。", false),
            (.narration, .bazong, "林秋回过头，轻声问：", false),
            (.named("林秋"), .fushiyu, "“前面就是你说的那座桥吗？”", false),
            (.named("叶青"), .bingjiao, "“对，过了桥，就到家了。”", true),
            (.narration, .bazong, "两个人都没有再说话。", true)
        ]
        preview.speakCast(lines.enumerated().map { index, line in
            CastPart(line: .init(text: line.2, role: line.0, offset: index, startsParagraph: line.3),
                     voice: line.1)
        }, from: 0, continues: false)
    }
}

private struct ZhLLActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.6))
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

struct OfflineSpeechModelControls: View {
    let installation: OfflineSpeechSynthesizer.InstallationState

    var body: some View {
        switch installation {
        case .checking:
            ProgressView("正在检查离线语音…")
        case .installed:
            EmptyView()
        case .downloading(let bytes):
            let total = max(OfflineSpeechSynthesizer.downloadByteCount, 1)
            let clamped = min(max(bytes, 0), total)
            let percentage = clamped * 100 / total
            ProgressView(value: Double(clamped), total: Double(total)) {
                Text(clamped == 0 ? "正在连接离线语音服务器…" : "正在下载离线语音")
            } currentValueLabel: {
                Text(String(format: "%lld%% · %.1f / %.1f MB", percentage, Double(clamped) / 1_000_000, Double(total) / 1_000_000))
                    .monospacedDigit()
            }
            .progressViewStyle(.linear)
            Button("取消下载", role: .destructive) {
                Task { await OfflineSpeechSynthesizer.shared.cancelInstallation() }
            }
        case .verifying:
            ProgressView("正在校验并安装离线语音…")
        case .unavailable, .failed:
            Button("下载离线语音（约 \((OfflineSpeechSynthesizer.downloadByteCount + 500_000) / 1_000_000) MB）", systemImage: "arrow.down.circle") {
                Task { try? await OfflineSpeechSynthesizer.shared.install() }
            }
            if case .failed(let error) = installation {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
    }
}
