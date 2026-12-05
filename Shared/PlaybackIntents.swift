import AppIntents

// The widget's buttons. Built into both the app and the widget: because they are audio
// intents, iOS runs them inside Vela itself (starting it in the background if needed),
// so playback keeps going after the button is pressed.

enum WidgetCommandRunner {
    @MainActor static func run(_ command: WidgetCommand) {
        #if !WIDGET_EXTENSION
        AppServices.handle(command)
        #endif
    }
}

@available(iOS 17.0, *)
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Plays or pauses the song in Vela.")
    init() {}
    func perform() async throws -> some IntentResult {
        await WidgetCommandRunner.run(.toggle)
        return .result()
    }
}

@available(iOS 17.0, *)
struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Song"
    static var description = IntentDescription("Skips to the next song in Vela.")
    init() {}
    func perform() async throws -> some IntentResult {
        await WidgetCommandRunner.run(.next)
        return .result()
    }
}

@available(iOS 17.0, *)
struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Song"
    static var description = IntentDescription("Goes back a song in Vela.")
    init() {}
    func perform() async throws -> some IntentResult {
        await WidgetCommandRunner.run(.previous)
        return .result()
    }
}

@available(iOS 17.0, *)
struct PlayLikedIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Liked Songs"
    static var description = IntentDescription("Plays your liked songs in Vela.")
    init() {}
    func perform() async throws -> some IntentResult {
        await WidgetCommandRunner.run(.playLiked)
        return .result()
    }
}

@available(iOS 17.0, *)
struct ShuffleAllIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Shuffle All Songs"
    static var description = IntentDescription("Shuffles your whole library in Vela.")
    init() {}
    func perform() async throws -> some IntentResult {
        await WidgetCommandRunner.run(.shuffleAll)
        return .result()
    }
}
