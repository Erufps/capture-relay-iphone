import Foundation

struct YouTubeLibrary {
    struct Library {
        let channel: String
        let recordings: [Recording]
    }

    enum Failure: LocalizedError {
        case request(Int, String?)
        case channel
        case pagination

        var errorDescription: String? {
            switch self {
            case .request(401, _): "Google 接続の有効期限が切れました。もう一度接続してください。"
            case .request(let code, let reason):
                "YouTube の一覧を取得できませんでした（\(code)\(reason.map { "・" + $0 } ?? "")）。"
            case .channel: "録画を保存した YouTube チャンネルのアカウントで接続してください。"
            case .pagination: "YouTube の一覧を最後まで取得できませんでした。"
            }
        }
    }

    private struct Page<T: Decodable>: Decodable {
        let items: [T]?
        let nextPageToken: String?
    }

    private struct Channel: Decodable {
        struct Details: Decodable {
            struct Playlists: Decodable { let uploads: String? }
            let relatedPlaylists: Playlists?
        }
        struct Snippet: Decodable { let title: String }
        let id: String
        let snippet: Snippet
        let contentDetails: Details?
    }

    private struct PlaylistItem: Decodable {
        struct Details: Decodable { let videoId: String? }
        let contentDetails: Details?
    }

    private struct Video: Decodable {
        struct Snippet: Decodable {
            let channelId: String
            let title: String
            let description: String
        }
        struct Status: Decodable {
            let privacyStatus: String
            let embeddable: Bool?
        }
        let id: String
        let snippet: Snippet?
        let status: Status?
    }

    private struct APIError: Decodable {
        struct Body: Decodable {
            struct Detail: Decodable { let reason: String? }
            let errors: [Detail]?
        }
        let error: Body
    }

    let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 25
        session = URLSession(configuration: configuration)
    }

    private func get<T: Decodable>(_ resource: String, _ query: [String: String], token: String) async throws -> Page<T> {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.googleapis.com"
        url.path = "/youtube/v3/" + resource
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let address = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: address)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            let reason = (try? JSONDecoder().decode(APIError.self, from: data))?.error.errors?.first?.reason
            throw Failure.request(response.statusCode, reason)
        }
        return try JSONDecoder().decode(Page<T>.self, from: data)
    }

    func load(token: String) async throws -> Library {
        let channels: Page<Channel> = try await get("channels", ["part": "snippet,contentDetails", "mine": "true"], token: token)
        guard let choices = channels.items, choices.count == 1, let channel = choices.first,
              let uploads = channel.contentDetails?.relatedPlaylists?.uploads else { throw Failure.channel }

        var visited = Set<String>()
        var pageToken: String?
        var recordings: [String: Recording] = [:]
        repeat {
            try Task.checkCancellation()
            var query = ["part": "contentDetails", "playlistId": uploads, "maxResults": "50"]
            if let pageToken {
                guard visited.insert(pageToken).inserted else { throw Failure.pagination }
                query["pageToken"] = pageToken
            }
            let page: Page<PlaylistItem> = try await get("playlistItems", query, token: token)
            let ids = (page.items ?? []).compactMap { $0.contentDetails?.videoId }.filter(Recording.validID)
            if !ids.isEmpty {
                let videos: Page<Video> = try await get(
                    "videos", ["part": "snippet,status", "id": ids.joined(separator: ",")], token: token
                )
                for video in videos.items ?? [] {
                    guard let status = video.status, let visibility = Recording.Visibility(rawValue: status.privacyStatus),
                          Recording.validID(video.id),
                          let details = video.snippet, details.channelId == channel.id,
                          let metadata = RecordingMetadata.extract(from: details.description) else { continue }
                    recordings[video.id] = Recording(
                        id: video.id, title: details.title, metadata: metadata,
                        visibility: visibility, embeddable: status.embeddable ?? true
                    )
                }
            }
            pageToken = page.nextPageToken
        } while pageToken != nil

        return Library(channel: channel.snippet.title, recordings: recordings.values.sorted {
            if $0.metadata.recorded == $1.metadata.recorded { return $0.id < $1.id }
            return $0.metadata.recorded > $1.metadata.recorded
        })
    }
}
