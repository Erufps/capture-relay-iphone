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
                Button { play(nil) } label: { PlaybackButtonLabel("再生", icon: "play.fill", accent: accent, primary: true) }
                    .buttonStyle(.plain)
            } else if let url = recording.youtubeURL() {
                Link(destination: url) { PlaybackButtonLabel("YouTube で再生", icon: "arrow.up.right", accent: accent) }
                    .buttonStyle(.plain)
            }
            if metadata.events.isEmpty {
                Text("イベント記録なし").font(.caption).foregroundStyle(.secondary)
            } else {
                RecordingTimeline(metadata: metadata, accent: accent)
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(Array(metadata.events.enumerated()), id: \.offset) { entry in
                            let marker = entry.element
                            if recording.canPlayInApp {
                                Button { play(marker.seconds) } label: { MarkerLabel(marker: marker, accent: accent) }
                                    .buttonStyle(.plain)
                            } else if let url = recording.youtubeURL(seconds: marker.seconds) {
                                Link(destination: url) { MarkerLabel(marker: marker, accent: accent) }
                                    .buttonStyle(.plain)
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

}

private extension SceneMarker.Kind {
    func tint(_ accent: Color) -> Color {
        switch self {
        case .death, .knockedOut: .pink
        case .assist: .mint
        case .knockdown: .orange
        case .kill, .bookmark: accent
        }
    }
}

private struct PlaybackButtonLabel: View {
    let title: String
    let icon: String
    let accent: Color
    let primary: Bool

    init(_ title: String, icon: String, accent: Color, primary: Bool = false) {
        self.title = title
        self.icon = icon
        self.accent = accent
        self.primary = primary
    }

    var body: some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .foregroundStyle(primary ? Color.black : accent)
            .background(primary ? accent : accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
    }
}

private struct MarkerLabel: View {
    let marker: SceneMarker
    let accent: Color
    var selected = false

    var body: some View {
        let color = marker.kind.tint(accent)
        HStack(spacing: 7) {
            Image(systemName: marker.kind.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 24, height: 24)
                .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(marker.kind.label).font(.caption2.weight(.semibold)).foregroundStyle(.primary)
                Text(SceneMarker.timeLabel(marker.seconds)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 46)
        .background(color.opacity(selected ? 0.18 : 0.055), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(selected ? 0.75 : 0.15)) }
        .accessibilityElement(children: .combine)
    }
}

private struct RecordingTimeline: View {
    private struct Group: Identifiable {
        let id: Int
        let x: CGFloat
        var members: [Int]
    }

    let metadata: RecordingMetadata
    let accent: Color
    var selected: Int? = nil
    var onSelect: ((Int) -> Void)? = nil

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { proxy in
                let inset: CGFloat = 18
                let width = max(0, proxy.size.width - 2 * inset)
                let groups = groupedMarkers(width: width, inset: inset)
                let track = ZStack(alignment: .topLeading) {
                    Path { path in
                        path.move(to: CGPoint(x: inset, y: 36))
                        path.addLine(to: CGPoint(x: inset + width, y: 36))
                        for step in 0...8 {
                            let x = inset + width * CGFloat(step) / 8
                            path.move(to: CGPoint(x: x, y: 36))
                            path.addLine(to: CGPoint(x: x, y: step.isMultiple(of: 4) ? 43 : 40))
                        }
                    }
                    .stroke(.white.opacity(0.30), lineWidth: 1)
                    ForEach(groups) { group in
                        badge(for: group)
                            .position(x: group.x, y: 21)
                    }
                }
                if let onSelect {
                    track.contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded { tap in
                        guard let group = groups.min(by: {
                            abs($0.x - tap.location.x) < abs($1.x - tap.location.x)
                        }) else { return }
                        let next = selected.flatMap { group.members.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                        onSelect(group.members[next % group.members.count])
                    })
                } else {
                    track
                }
            }
            .frame(height: 44)
            HStack {
                Text("0:00")
                Spacer()
                Text(SceneMarker.timeLabel(metadata.duration / 2))
                Spacer()
                Text(SceneMarker.timeLabel(metadata.duration))
            }
            .padding(.horizontal, 12)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.bottom, 8)
        .background(.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private func groupedMarkers(width: CGFloat, inset: CGFloat) -> [Group] {
        let duration = max(1, metadata.duration)
        var groups: [Group] = []
        for (index, marker) in metadata.events.enumerated() {
            let x = inset + width * CGFloat(marker.seconds / duration)
            if let last = groups.indices.last, x - groups[last].x < 36 {
                groups[last].members.append(index)
            } else {
                groups.append(Group(id: index, x: x, members: [index]))
            }
        }
        return groups
    }

    private func badge(for group: Group) -> some View {
        let active = selected.map { group.members.contains($0) } ?? false
        let marker = metadata.events[active ? (selected ?? group.id) : group.id]
        let color = marker.kind.tint(accent)
        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: marker.kind.symbol).font(.system(size: 10, weight: .semibold))
                if group.members.count > 1 {
                    let count = group.members.count
                    Text(count > 99 ? "99+" : String(count)).font(.system(size: 8, weight: .bold, design: .monospaced))
                }
            }
            .padding(.horizontal, 4)
            .frame(minWidth: 21, minHeight: 20)
            .foregroundStyle(active ? Color.black : color)
            .background(active ? color : Color(red: 0.13, green: 0.13, blue: 0.20), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(0.65)) }
            Rectangle().fill(color.opacity(active ? 1 : 0.48)).frame(width: 1, height: 7)
            Circle().fill(color).frame(width: 4, height: 4)
        }
        .zIndex(active ? 1 : 0)
    }
}

private struct PlaybackRequest: Identifiable {
    let id = UUID()
    let recording: Recording
    let seconds: Double?
}

private struct MarkerSeek: Equatable {
    let id = UUID()
    let seconds: Double
}

private struct PlaybackScreen: View {
    let request: PlaybackRequest
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Int?
    @State private var seek: MarkerSeek?
    private let accent = Color(red: 0.73, green: 0.66, blue: 1)

    private var metadata: RecordingMetadata { request.recording.metadata }
    private var position: Double? { seek?.seconds ?? request.seconds }

    private func choose(_ index: Int) {
        selected = index
        seek = MarkerSeek(seconds: metadata.events[index].seconds)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Color.black
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .frame(minHeight: 200)
                        .overlay {
                            YouTubeWebPlayer(recording: request.recording, start: request.seconds, seek: seek)
                        }
                    Text(request.recording.title).font(.headline)
                    if !metadata.events.isEmpty {
                        HStack {
                            Text("シーンマーカー").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            Spacer()
                            if let position {
                                Text(SceneMarker.timeLabel(position)).font(.subheadline.monospacedDigit()).foregroundStyle(accent)
                                    .accessibilityLabel("指定位置 \(SceneMarker.timeLabel(position))")
                            }
                        }
                        RecordingTimeline(metadata: metadata, accent: accent, selected: selected, onSelect: choose)
                        ScrollViewReader { scroll in
                            ScrollView(.horizontal) {
                                HStack(spacing: 7) {
                                    ForEach(Array(metadata.events.enumerated()), id: \.offset) { index, marker in
                                        Button { choose(index) } label: {
                                            MarkerLabel(marker: marker, accent: accent, selected: index == selected)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(index == selected ? .isSelected : [])
                                        .id(index)
                                    }
                                }
                            }
                            .onChange(of: selected, initial: true) { _, index in
                                if let index { scroll.scrollTo(index, anchor: .center) }
                            }
                        }
                        if metadata.truncated {
                            Text("一部のマーカーを省略しています。").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("イベント記録なし").font(.caption).foregroundStyle(.secondary)
                    }
                    if let external = request.recording.youtubeURL(seconds: position) {
                        Link(destination: external) {
                            PlaybackButtonLabel("YouTube で開く", icon: "arrow.up.right", accent: accent)
                        }
                        .buttonStyle(.plain)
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
        .onAppear {
            if let seconds = request.seconds {
                selected = metadata.events.firstIndex { $0.seconds == seconds }
            }
        }
    }
}

private struct YouTubeWebPlayer: UIViewRepresentable {
    let recording: Recording
    let start: Double?
    let seek: MarkerSeek?

    final class Coordinator: NSObject, WKNavigationDelegate {
        private var pending: MarkerSeek?
        private var finished = false

        func send(_ seek: MarkerSeek?, to player: WKWebView) {
            guard let seek, seek != pending, seek.seconds.isFinite else { return }
            pending = seek
            if finished { flush(to: player) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
            flush(to: webView)
        }

        private func flush(to player: WKWebView) {
            guard let pending else { return }
            player.evaluateJavaScript("window.captureRelaySeek(\(pending.seconds))", completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let settings = WKWebViewConfiguration()
        settings.allowsInlineMediaPlayback = true
        settings.websiteDataStore = .nonPersistent()
        let player = WKWebView(frame: .zero, configuration: settings)
        player.navigationDelegate = context.coordinator
        player.isOpaque = false
        player.backgroundColor = .black
        player.scrollView.backgroundColor = .black
        if let bundleID = Bundle.main.bundleIdentifier,
           let origin = URL(string: "https://" + bundleID.lowercased()),
           let url = recording.embeddedURL(seconds: start, origin: origin) {
            player.loadHTMLString(Self.playerPage(embed: url), baseURL: origin)
        }
        return player
    }

    func updateUIView(_ player: WKWebView, context: Context) {
        context.coordinator.send(seek, to: player)
    }

    static func dismantleUIView(_ player: WKWebView, coordinator: Coordinator) {
        player.navigationDelegate = nil
        player.stopLoading()
        player.loadHTMLString("", baseURL: nil)
    }

    private static func playerPage(embed: URL) -> String {
        let src = embed.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
        return """
        <!doctype html>
        <html lang="ja"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,iframe{width:100%;height:100%;margin:0;border:0;background:#000}iframe{display:block}</style>
        </head><body>
        <iframe id="youtube" title="YouTube 動画プレーヤー" src="\(src)" allow="autoplay; encrypted-media; picture-in-picture" allowfullscreen></iframe>
        <script>
        let playback;
        let ready = false;
        let pending;
        window.captureRelaySeek = (seconds) => {
          if (!Number.isFinite(seconds) || seconds < 0) return;
          if (ready) playback.seekTo(seconds, true);
          else pending = seconds;
        };
        window.onYouTubeIframeAPIReady = () => {
          playback = new YT.Player('youtube', {events: {
            onReady: (event) => {
              playback = event.target;
              ready = true;
              if (pending !== undefined) {
                playback.seekTo(pending, true);
                pending = undefined;
              }
            }
          }});
        };
        </script>
        <script async src="https://www.youtube.com/iframe_api"></script>
        </body></html>
        """
    }
}
