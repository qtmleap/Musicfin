import Foundation
import XCTest

extension CaptureScreensUITests {
    /// ID を直接指定して Jellyfin item を照合する。撮影対象の親子関係を表示名から推測しない。
    func apiItem(id: String) -> APISearchResult.Item? {
        guard let baseURL = URL(string: serverURL) else { return nil }
        let deviceID = UUID().uuidString
        let baseAuthorization =
            #"MediaBrowser Client="Musicfin", Device="iOS Simulator", DeviceId="\#(deviceID)", Version="0.1.0""#
        var authentication = URLRequest(url: baseURL.appending(path: "/Users/AuthenticateByName"))
        authentication.httpMethod = "POST"
        authentication.setValue(baseAuthorization, forHTTPHeaderField: "Authorization")
        authentication.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authentication.httpBody = try? JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        guard let (data, response) = synchronousData(for: authentication),
            (response as? HTTPURLResponse)?.statusCode == 200,
            let session = try? JSONDecoder().decode(APIAuthentication.self, from: data)
        else { return nil }

        var components = URLComponents(url: baseURL.appending(path: "/Items"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "userId", value: session.user.id),
            URLQueryItem(name: "ids", value: id),
            URLQueryItem(name: "fields", value: "ParentId"),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(baseAuthorization + #", Token="\#(session.accessToken)""#, forHTTPHeaderField: "Authorization")
        guard let (itemData, itemResponse) = synchronousData(for: request),
            (itemResponse as? HTTPURLResponse)?.statusCode == 200,
            let result = try? JSONDecoder().decode(APISearchResult.self, from: itemData)
        else { return nil }
        return result.items.first
    }

    func replyItem() -> APISearchResult.Item? {
        apiItem(id: Self.replyItemID)
    }

    private func apiSearch(query: String) -> APISearchResult? {
        guard let baseURL = URL(string: serverURL) else { return nil }
        let deviceID = UUID().uuidString
        let baseAuthorization =
            #"MediaBrowser Client="Musicfin", Device="iOS Simulator", DeviceId="\#(deviceID)", Version="0.1.0""#
        var authentication = URLRequest(url: baseURL.appending(path: "/Users/AuthenticateByName"))
        authentication.httpMethod = "POST"
        authentication.setValue(baseAuthorization, forHTTPHeaderField: "Authorization")
        authentication.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authentication.httpBody = try? JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])

        guard let (authenticationData, authenticationResponse) = synchronousData(for: authentication),
            (authenticationResponse as? HTTPURLResponse)?.statusCode == 200,
            let session = try? JSONDecoder().decode(APIAuthentication.self, from: authenticationData)
        else { return nil }

        var components = URLComponents(url: baseURL.appending(path: "/Items"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "userId", value: session.user.id),
            URLQueryItem(name: "fields", value: "PrimaryImageAspectRatio,ParentId,Genres,ChildCount"),
            URLQueryItem(name: "searchTerm", value: query),
            URLQueryItem(name: "includeItemTypes", value: "Audio,MusicAlbum,MusicArtist,Playlist"),
            URLQueryItem(name: "recursive", value: "true"),
            URLQueryItem(name: "limit", value: "40"),
        ]
        guard let url = components?.url else { return nil }
        var search = URLRequest(url: url)
        search.setValue(baseAuthorization + #", Token="\#(session.accessToken)""#, forHTTPHeaderField: "Authorization")
        guard let (searchData, searchResponse) = synchronousData(for: search),
            (searchResponse as? HTTPURLResponse)?.statusCode == 200,
            let result = try? JSONDecoder().decode(APISearchResult.self, from: searchData)
        else { return nil }
        return result
    }

    /// XCTest の同期フローから API を照合するため、短い URLSession 処理だけを待つ。
    private func synchronousData(for request: URLRequest) -> (Data, URLResponse)? {
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var output: (Data, URLResponse)?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if let data, let response { output = (data, response) }
            semaphore.signal()
        }.resume()
        return semaphore.wait(timeout: .now() + 20) == .success ? output : nil
    }
}
