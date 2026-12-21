import Foundation
import os

final class URLProtocolStub: URLProtocol {
    enum Stub: Sendable {
        case http(Int, Data, type: String = "audio/mpeg", retryAfter: String? = nil)
        case failure(URLError.Code)
    }

    private struct State {
        var stubs: ArraySlice<Stub>
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State(stubs: []))

    static var requests: [URLRequest] {
        state.withLock { $0.requests }
    }

    static func session(_ stubs: [Stub]) -> URLSession {
        state.withLock { $0 = State(stubs: stubs[...]) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: config)
    }

    override static func canInit(with _: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let stub = Self.state.withLock { [request] state in
            state.requests.append(request)
            return state.stubs.popFirst()
        }
        switch stub {
        case let .http(status, data, type, retryAfter):
            var headers = ["Content-Type": type]
            headers["Retry-After"] = retryAfter
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case nil:
            client?.urlProtocol(self, didFailWithError: NSError(domain: "URLProtocolStub", code: 1))
        }
    }

    override func stopLoading() {}
}
