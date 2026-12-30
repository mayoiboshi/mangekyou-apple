import AVFoundation
import SwiftUI
import MangekyouCore

/// A separate, non-mutating reader for the lines retained by the VM.
/// It never moves the script's program counter or replaces story audio.
struct SecondHistoryView: View {
    let lines: [ScriptMachine.DialogueHistoryLine]
    let gain: Float
    let replay: (String) async throws -> (Data,Float)
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var voicedOnly = false
    @State private var current: Int?
    @State private var lineGain: Float = 1
    @State private var player: AVAudioPlayer?
    @State private var loading: Task<Void,Never>?
    @State private var problem: String?
    @State private var token = UUID()

    static func matches(_ line: ScriptMachine.DialogueHistoryLine, query: String, voicedOnly: Bool) -> Bool {
        (!voicedOnly || !line.voice.isEmpty) && (query.isEmpty ||
            line.speaker.localizedCaseInsensitiveContains(query) || line.text.localizedCaseInsensitiveContains(query))
    }

    private var results: [Int] {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return lines.indices.reversed().filter { Self.matches(lines[$0],query:q,voicedOnly:voicedOnly) }
    }

    private func stop() {
        token = UUID()
        loading?.cancel()
        loading = nil
        current = nil
        player?.stop()
        player = nil
    }

    private func cancelHiddenVoice() {
        if let current, !results.contains(current) { stop() }
        problem = nil
    }

    private func play(_ index: Int) {
        let wasPlaying = current == index
        stop()
        problem = nil
        guard !wasPlaying else { return }
        current = index
        let id = token
        loading = Task { @MainActor in
            do {
                let (bytes,volume) = try await replay(lines[index].voice)
                guard !Task.isCancelled, id == token else { return }
                let next = try AVAudioPlayer(data:bytes)
                try PlayerMovie.validateDuration(next.duration)
                lineGain = volume
                next.volume = gain * volume
                guard next.play() else { throw ResourceError.rejected("history_voice_unavailable") }
                player = next
                while !Task.isCancelled && next.isPlaying {
                    try await Task.sleep(for:.milliseconds(120))
                }
            } catch is CancellationError { return }
            catch { if token == id { problem = "这句语音暂时无法播放。" } }
            if token == id { stop() }
        }
    }

    var body: some View {
        let visible = results
        VStack(spacing:0) {
            HStack(spacing:12) {
                Label("对话记录",systemImage:"text.bubble").font(.title2.weight(.semibold))
                Text("\(visible.count) / \(lines.count)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal,24).padding(.top,20)
            HStack(spacing:16) {
                TextField("搜索角色或对白",text:$query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("player.history.search")
                    .overlay(alignment:.trailing) {
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain).padding(.trailing,6).accessibilityLabel("清除搜索")
                        }
                    }
                Toggle("只看有语音的对白",isOn:$voicedOnly).toggleStyle(.checkbox)
            }.padding(.horizontal,24).padding(.vertical,16)
            Divider()
            if visible.isEmpty {
                ContentUnavailableView(lines.isEmpty ? "还没有对话记录" : "没有匹配的对白",
                    systemImage:lines.isEmpty ? "text.bubble" : "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        ForEach(visible,id:\.self) { index in
                            let entry = lines[index]
                            HStack(alignment:.top,spacing:14) {
                                VStack(alignment:.leading,spacing:7) {
                                    Text(entry.speaker.isEmpty ? "旁白" : entry.speaker)
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(entry.speaker.isEmpty ? Color.secondary : Color.cyan)
                                    Text(entry.text).lineSpacing(4).textSelection(.enabled)
                                        .fixedSize(horizontal:false,vertical:true)
                                }
                                Spacer(minLength:4)
                                if !entry.voice.isEmpty {
                                    Button { play(index) } label: {
                                        Image(systemName:current==index ? "stop.fill" : "speaker.wave.2")
                                            .frame(width:28,height:26)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(current==index ? "停止重听" : "重听这句语音")
                                    .accessibilityLabel(current==index ? "停止重听" : "重听语音")
                                    .accessibilityIdentifier("player.history.voice.\(index)")
                                }
                            }
                            .padding(.vertical,14).padding(.horizontal,24)
                            .background(current==index ? Color.accentColor.opacity(0.12) : Color.clear)
                            Divider().padding(.horizontal,24)
                        }
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(.orange).padding(8) }
        }
        .frame(minWidth:510,idealWidth:650,minHeight:360,idealHeight:540)
        .onChange(of:gain) { _,value in player?.volume=value * lineGain }
        .onChange(of:query) { _,_ in cancelHiddenVoice() }
        .onChange(of:voicedOnly) { _,_ in cancelHiddenVoice() }
        .onDisappear(perform:stop)
    }
}
