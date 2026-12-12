import GoogleSignIn
import SwiftUI
import UIKit
import WebKit

@main
struct CaptureRelayApp: App {
    @StateObject private var model = LibraryModel()

    var body: some Scene {
        WindowGroup {
            LibraryView(model: model)
                .preferredColorScheme(.dark)
                .onOpenURL { _ = GIDSignIn.sharedInstance.handle($0) }
                .task { await model.restore() }
        }
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    private static let readScope = "https://www.googleapis.com/auth/youtube.readonly"
    private let library = YouTubeLibrary()
    private var didRestore = false

    @Published private(set) var recordings: [Recording] = []
    @Published private(set) var channel = ""
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var message = "録画を保存した Google アカウントに接続してください。"

    private var configured: Bool {
        guard let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String else { return false }
        return clientID.hasSuffix(".apps.googleusercontent.com") && !clientID.contains("REPLACE_ME")
    }

    func restore() async {
        guard !didRestore, !busy else { return }
        didRestore = true
        guard configured, GIDSignIn.sharedInstance.hasPreviousSignIn() else { return }
        await run {
            let user = try await GIDSignIn.sharedInstance.restorePreviousSignIn()
            try await self.load(user)
        }
    }

    func connect() async {
        guard !busy else { return }
        guard configured else {
            message = "iOS 用 OAuth クライアント ID を Config.xcconfig に設定してください。"
            return
        }
        guard let presenter = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive }).flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController else {
            message = "Google の認証画面を開けませんでした。もう一度お試しください。"
            return
        }
        var visible = presenter
        while let next = visible.presentedViewController { visible = next }
        await run {
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: visible, hint: nil, additionalScopes: [Self.readScope]
            )
            try await self.load(result.user)
        }
    }

    func reload() async {
        guard let user = GIDSignIn.sharedInstance.currentUser else {
            disconnect()
            return
        }
        await run { try await self.load(user) }
    }

    func disconnect() {
        guard !busy else { return }
        GIDSignIn.sharedInstance.signOut()
        clearLibrary()
        message = "録画を保存した Google アカウントに接続してください。"
    }

    private func clearLibrary() {
        connected = false
        channel = ""
        recordings = []
    }

    private func load(_ user: GIDGoogleUser) async throws {
        guard user.grantedScopes?.contains(Self.readScope) == true else {
            clearLibrary()
            message = "Google に接続し、YouTube の読み取りを許可してください。"
            return
        }
        let freshUser = try await user.refreshTokensIfNeeded()
        let result = try await library.load(token: freshUser.accessToken.tokenString)
        recordings = result.recordings
        channel = result.channel
        connected = true
        message = result.recordings.isEmpty ? "同期済みの録画はまだありません。" : ""
    }

    private func run(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await operation()
        } catch YouTubeLibrary.Failure.request(401, _) {
            GIDSignIn.sharedInstance.signOut()
            clearLibrary()
            message = "Google にもう一度接続してください。"
        } catch is CancellationError {
            return
        } catch {
            if !connected { GIDSignIn.sharedInstance.signOut() }
            message = error.localizedDescription
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @State private var game: String?
    @State private var playback: PlaybackRequest?
    private let accent = Color(red: 0.73, green: 0.66, blue: 1)

    private var games: [String] {
        Set(model.recordings.map { $0.metadata.game }).sorted()
    }

    private var visibleRecordings: [Recording] {
        guard let game, games.contains(game) else { return model.recordings }
        return model.recordings.filter { $0.metadata.game == game }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.connected {
                        Text("\(model.channel) · 録画 \(model.recordings.count) 件")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Button("Google に接続") { Task { await model.connect() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy)
                    }
                    if model.busy {
                        ProgressView("接続・取得中…")
                    } else if !model.message.isEmpty {
                        Text(model.message).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !games.isEmpty {
                        Picker("ゲーム", selection: $game) {
                            Text("すべてのゲーム").tag(nil as String?)
                            ForEach(games, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityLabel("ゲームで絞り込む")
                    }
                    ForEach(visibleRecordings) { recording in
                        RecordingCard(recording: recording, accent: accent) { seconds in
                            playback = PlaybackRequest(recording: recording, seconds: seconds)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color(red: 0.065, green: 0.07, blue: 0.11))
            .navigationTitle("録画ライブラリ")
            .fullScreenCover(item: $playback) { request in
                PlaybackScreen(request: request)
            }
            .toolbar {
                if model.connected {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("更新", systemImage: "arrow.clockwise") { Task { await model.reload() } }
                            Button("Google から切断", systemImage: "rectangle.portrait.and.arrow.right") {
                                game = nil
                                model.disconnect()
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").accessibilityLabel("ライブラリの操作")
                        }
                        .disabled(model.busy)
                    }
                }
            }
            .refreshable {
                if model.connected { await model.reload() }
            }
            .tint(accent)
        }
    }
}

private struct RecordingCard: View {
    let recording: Recording
    let accent: Color
    let play: (Double?) -> Void

    private var metadata: RecordingMetadata { recording.metadata }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(recording.title).font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(recording.visibility.label) · \(metadata.game) · \(metadata.recorded.replacingOccurrences(of: "T", with: " "))")
                .font(.caption).foregroundStyle(.secondary)
            if recording.canPlayInApp {
                Button { play(nil) } label: { Label("再生", systemImage: "play.fill") }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            } else if let url = recording.youtubeURL() {
                Link(destination: url) { Label("YouTube で再生", systemImage: "play.fill") }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
            if metadata.events.isEmpty {
                Text("イベント記録なし").font(.caption).foregroundStyle(.secondary)
            } else {
                timeline
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(Array(metadata.events.enumerated()), id: \.offset) { entry in
                            let marker = entry.element
                            if recording.canPlayInApp {
                                Button { play(marker.seconds) } label: { markerLabel(marker) }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(markerColor(marker.kind))
                            } else if let url = recording.youtubeURL(seconds: marker.seconds) {
                                Link(destination: url) { markerLabel(marker) }
                                    .foregroundStyle(markerColor(marker.kind))
                            }
                        }
                    }
                }
                if metadata.truncated {
                    Text("一部のマーカーを省略しています。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.105, green: 0.11, blue: 0.16), in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.12)) }
    }

    private var timeline: some View {
        VStack(spacing: 3) {
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 16)
                ZStack(alignment: .bottomLeading) {
                    Capsule().fill(.white.opacity(0.25)).frame(height: 3)
                    ForEach(Array(metadata.events.enumerated()), id: \.offset) { entry in
                        let marker = entry.element
                        Image(systemName: marker.kind.symbol).font(.system(size: 11, weight: .bold))
                            .foregroundStyle(markerColor(marker.kind))
                            .position(x: 8 + width * CGFloat(marker.seconds / max(1, metadata.duration)), y: 10)
                    }
                }
            }
            .frame(height: 23)
            HStack {
                Text("0:00")
                Spacer()
                Text(SceneMarker.timeLabel(metadata.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }

    private func markerLabel(_ marker: SceneMarker) -> some View {
        Label("\(marker.kind.label) \(SceneMarker.timeLabel(marker.seconds))", systemImage: marker.kind.symbol)
            .font(.subheadline)
            .padding(.horizontal, 10).frame(minHeight: 44)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func markerColor(_ kind: SceneMarker.Kind) -> Color {
        switch kind {
        case .death, .knockedOut: .pink
        case .assist: .mint
        case .knockdown: .orange
        case .kill, .bookmark: accent
        }
    }
}

private struct PlaybackRequest: Identifiable {
    let id = UUID()
    let recording: Recording
    let seconds: Double?
}

private struct PlaybackScreen: View {
    let request: PlaybackRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let embed = request.recording.embeddedURL(seconds: request.seconds) {
                        Color.black
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .frame(minHeight: 200)
                            .overlay { YouTubeWebPlayer(url: embed) }
                    }
                    Text(request.recording.title).font(.headline)
                    if let seconds = request.seconds {
                        Text("開始位置 \(SceneMarker.timeLabel(seconds))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let external = request.recording.youtubeURL(seconds: request.seconds) {
                        Link("YouTube で開く", destination: external)
                    }
                }
                .frame(maxWidth: 850)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
            }
            .navigationTitle("録画の再生")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}

private struct YouTubeWebPlayer: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.allowsInlineMediaPlayback = true
        settings.websiteDataStore = .nonPersistent()
        let player = WKWebView(frame: .zero, configuration: settings)
        player.isOpaque = false
        player.backgroundColor = .black
        player.scrollView.backgroundColor = .black
        var request = URLRequest(url: url)
        if let bundleID = Bundle.main.bundleIdentifier {
            request.setValue("https://" + bundleID.lowercased(), forHTTPHeaderField: "Referer")
        }
        player.load(request)
        return player
    }

    func updateUIView(_ player: WKWebView, context: Context) {}

    static func dismantleUIView(_ player: WKWebView, coordinator: ()) {
        player.stopLoading()
        player.loadHTMLString("", baseURL: nil)
    }
}
