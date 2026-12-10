import SwiftUI

struct ShellSpeechBar: View {
    let speech: ShellSpeechController

    var body: some View {
        HStack(spacing: 2) {
            if speech.mode == .book {
                ShellBarButton(title: "Previous Sentence", systemImage: "backward.fill") { speech.skipBackward() }
            }
            playButton
            if speech.mode == .book {
                ShellBarButton(title: "Next Sentence", systemImage: "forward.fill") { speech.skipForward() }
                Divider()
                    .frame(height: 22)
                    .padding(.horizontal, 6)
                speedMenu
                voiceMenu
                timerMenu
            } else {
                Text("Reading Selection")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                voiceMenu
            }
            ShellBarButton(title: "Stop Reading Aloud", systemImage: "xmark") { speech.stop() }
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Read Aloud"))
    }

    @ViewBuilder
    private var playButton: some View {
        if speech.isLoading {
            ProgressView()
                .frame(width: 44, height: 44)
                .accessibilityLabel(Text("Loading"))
        } else {
            Button {
                speech.togglePlayPause()
            } label: {
                Image(systemName: speech.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 48, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.primary)
            .hoverEffect(.highlight)
            .accessibilityLabel(speech.isPlaying ? Text("Pause") : Text("Play"))
        }
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: Binding(get: { AppSettings.shared.ttsRate }, set: { speech.setRate($0) })) {
                ForEach(ShellSpeechController.rates, id: \.self) { rate in
                    Text(verbatim: Self.rateLabel(rate)).tag(rate)
                }
            }
        } label: {
            Text(verbatim: Self.rateLabel(AppSettings.shared.ttsRate))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Speaking Rate"))
        .accessibilityValue(Text(verbatim: Self.rateLabel(AppSettings.shared.ttsRate)))
    }

    private var voiceMenu: some View {
        let selected = speech.selectedVoiceIdentifier
        return Menu {
            voiceMenuContent(selected: selected)
        } label: {
            Image(systemName: "person.wave.2")
                .font(.system(size: 17, weight: .medium))
                .symbolVariant(selected == nil ? .none : .fill)
                .foregroundStyle(selected == nil ? Color.primary : RBTheme.accent)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Voice"))
        .accessibilityValue(speech.selectedVoiceName.map { Text(verbatim: $0) } ?? Text("Automatic"))
        .help(Text("Voice"))
    }

    @ViewBuilder
    private func voiceMenuContent(selected: String?) -> some View {
        let layout = speech.voiceMenuLayout()
        Section {
            Toggle(isOn: voiceBinding(nil, selected: selected)) {
                Text("Automatic")
                Text("Best voice for the language of the text")
            }
        }
        ForEach(layout.inline) { group in
            Section(group.title) {
                ForEach(group.voices) { voice in
                    voiceToggle(voice, selected: selected)
                }
            }
        }
        if !layout.related.isEmpty || !layout.other.isEmpty {
            Section {
                ForEach(layout.related) { group in
                    voiceSubmenu(group, selected: selected)
                }
                if !layout.other.isEmpty {
                    Menu("Other Languages", systemImage: "globe") {
                        ForEach(layout.other) { group in
                            voiceSubmenu(group, selected: selected)
                        }
                    }
                }
            }
        }
        if layout.isEmpty {
            Text("No voices are installed. You can download voices in the Settings app.")
        }
    }

    private func voiceSubmenu(_ group: ShellVoiceGroup, selected: String?) -> some View {
        Menu {
            ForEach(group.voices) { voice in
                voiceToggle(voice, selected: selected)
            }
        } label: {
            Text(group.title)
            if let current = group.voices.first(where: { $0.id == selected }) {
                Text(current.name)
            }
        }
    }

    private func voiceToggle(_ voice: ShellVoiceOption, selected: String?) -> some View {
        Toggle(isOn: voiceBinding(voice.id, selected: selected)) {
            Text(verbatim: voice.name)
            if let detail = voice.detail {
                Text(detail)
            }
        }
    }

    private func voiceBinding(_ identifier: String?, selected: String?) -> Binding<Bool> {
        Binding(
            get: { selected == identifier },
            set: { isOn in
                if isOn { speech.setVoice(identifier) }
            }
        )
    }

    private var timerMenu: some View {
        Menu {
            Picker("Sleep Timer", selection: Binding(get: { AppSettings.shared.ttsTimerMinutes }, set: { speech.setSleepTimer(minutes: $0) })) {
                ForEach(ShellSpeechController.sleepTimerOptions, id: \.self) { minutes in
                    if minutes == 0 {
                        Text("Off").tag(minutes)
                    } else {
                        Text("\(minutes) min").tag(minutes)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: speech.sleepDeadline == nil ? "moon.zzz" : "moon.zzz.fill")
                if let deadline = speech.sleepDeadline {
                    Text(deadline, style: .timer)
                        .monospacedDigit()
                        .font(.subheadline.weight(.medium))
                }
            }
            .foregroundStyle(speech.sleepDeadline == nil ? Color.primary : RBTheme.accent)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("Sleep Timer"))
    }

    static func rateLabel(_ rate: Double) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}
