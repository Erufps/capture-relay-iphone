import Foundation

struct SceneMarker: Decodable {
    enum Kind: String, Decodable {
        case kill, death, assist, knockdown, knockedOut = "knocked_out", bookmark

        var label: String {
            switch self {
            case .kill: "キル"
            case .death: "デス"
            case .assist: "アシスト"
            case .knockdown: "ダウン獲得"
            case .knockedOut: "ダウン"
            case .bookmark: "ブックマーク"
            }
        }

        var symbol: String {
            switch self {
            case .kill: "sparkle"
            case .death: "xmark.circle.fill"
            case .assist: "plus.circle.fill"
            case .knockdown: "arrow.down.right.circle.fill"
            case .knockedOut: "arrow.down.circle.fill"
            case .bookmark: "bookmark.fill"
            }
        }
    }

    let seconds: Double
    let kind: Kind

    init(from decoder: Decoder) throws {
        var tuple = try decoder.unkeyedContainer()
        seconds = try tuple.decode(Double.self)
        kind = try tuple.decode(Kind.self)
    }

    static func timeLabel(_ seconds: Double) -> String {
        let t = Int(seconds.rounded(.down))
        if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) }
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct RecordingMetadata: Decodable {
    let game: String
    let recorded: String
    let duration: Double
    let events: [SceneMarker]
    let truncated: Bool

    static func extract(from description: String) -> Self? {
        for line in description.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, parts[0] == "CaptureRelay/1", parts[1].count == 64,
                  parts[1].allSatisfy({ "0123456789abcdef".contains($0) }),
                  let parsed = try? JSONDecoder().decode(Self.self, from: Data(parts[2].utf8)),
                  parsed.duration.isFinite, (0...604_800).contains(parsed.duration) else { continue }
            return Self(
                game: parsed.game, recorded: parsed.recorded, duration: parsed.duration,
                events: parsed.events.filter { $0.seconds.isFinite && (0...parsed.duration).contains($0.seconds) }
                    .sorted { $0.seconds < $1.seconds },
                truncated: parsed.truncated
            )
        }
        return nil
    }
}

struct Recording: Identifiable {
    enum Visibility: String {
        case privateVideo = "private", unlisted

        var label: String { self == .unlisted ? "限定公開" : "非公開" }
    }

    let id: String
    let title: String
    let metadata: RecordingMetadata
    let visibility: Visibility
    let embeddable: Bool

    var canPlayInApp: Bool { visibility == .unlisted && embeddable }

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func youtubeURL(seconds: Double? = nil) -> URL? {
        guard Self.validID(id) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: id)]
        if let seconds, seconds.isFinite, (0...604_800).contains(seconds) {
            components.queryItems?.append(URLQueryItem(name: "t", value: "\(Int(seconds.rounded(.down)))s"))
        }
        return components.url
    }

    func embeddedURL(seconds: Double?, origin: URL) -> URL? {
        guard canPlayInApp, Self.validID(id) else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.youtube.com"
        url.path = "/embed/" + id
        url.queryItems = [
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "hl", value: "ja"),
            URLQueryItem(name: "enablejsapi", value: "1"),
            URLQueryItem(name: "origin", value: origin.absoluteString)
        ]
        if let seconds, seconds.isFinite, (0...604_800).contains(seconds) {
            url.queryItems?.append(URLQueryItem(name: "start", value: String(Int(seconds.rounded(.down)))))
        }
        return url.url
    }

}
