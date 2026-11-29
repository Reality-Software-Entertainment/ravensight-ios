import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Ravensight

/// The upload host check, version 1, against the shared cases
/// (Fixtures/upload-host-vectors.json, a byte-identical copy of the
/// platform's file), and the transport refusing a redirect on the upload.
final class RavensightUploadHostTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Case: Decodable {
            let name: String
            let url: String
            let ok: Bool
        }
        let version: Int
        let maxLength: Int
        let allowedHosts: [String]
        let legacyHostSha256: [String]
        let testLegacyHost: String
        let testLegacyHostSha256: String
        let cases: [Case]
    }

    private func vectors() throws -> Vectors {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "upload-host-vectors", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    func testEveryUploadHostVectorMatches() throws {
        let file = try vectors()
        XCTAssertEqual(file.version, 1, "the contract version this SDK was built to")
        XCTAssertGreaterThanOrEqual(file.cases.count, 40)
        for vector in file.cases {
            XCTAssertEqual(
                RavensightClient.uploadAddressAllowed(
                    vector.url, allowedHosts: file.allowedHosts, legacyHostSha256: [file.testLegacyHostSha256]),
                vector.ok, vector.name)
        }
    }

    func testTheTestLegacyDigestIsTheHostsSHA256() throws {
        let file = try vectors()
        XCTAssertEqual(RavensightReport.sha256Hex(Data(file.testLegacyHost.utf8)), file.testLegacyHostSha256)
    }

    func testTheLengthLimit() throws {
        let file = try vectors()
        let prefix = "https://files.ravensight.io/"
        let exact = prefix + String(repeating: "a", count: file.maxLength - prefix.count)
        XCTAssertEqual(exact.count, file.maxLength)
        XCTAssertTrue(RavensightClient.uploadAddressAllowed(exact), "exactly the limit is accepted")
        XCTAssertFalse(RavensightClient.uploadAddressAllowed(exact + "a"), "one over the limit is refused")
    }

    func testTheBuiltInListsMatchTheSharedFile() throws {
        let file = try vectors()
        XCTAssertEqual(RavensightClient.uploadAllowedHosts, file.allowedHosts)
        XCTAssertEqual(RavensightClient.uploadLegacyHostSha256, file.legacyHostSha256)
        XCTAssertEqual(RavensightClient.uploadAddressMaxLength, file.maxLength)
        // The built-in lists are the defaults: the test legacy host is not on them.
        XCTAssertTrue(RavensightClient.uploadAddressAllowed("https://files.ravensight.io/reports/"))
        XCTAssertFalse(RavensightClient.uploadAddressAllowed("https://\(file.testLegacyHost)/"))
    }

    // MARK: The URLSession transport and redirects

    private func send(_ request: RavensightRequest) -> RavensightResponse? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        let transport = RavensightURLSessionTransport(configuration: configuration)
        var answer: RavensightResponse?
        let done = expectation(description: "sent")
        transport.send(request) { response in
            answer = response
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return answer
    }

    func testTheUploadRequestDoesNotFollowARedirect() {
        RedirectingProtocol.reset()
        let request = RavensightClient.multipartUpload(url: "https://redirect.test/start", fields: ["key": "k"], file: Data([1, 2, 3]))
        XCTAssertFalse(request.followRedirects)
        let response = send(request)
        XCTAssertEqual(response?.status, 302, "the 3xx comes back as the answer")
        XCTAssertEqual(RedirectingProtocol.paths, ["/start"], "the redirect target is never asked for")
    }

    func testOtherRequestsStillFollowRedirects() {
        RedirectingProtocol.reset()
        let response = send(RavensightRequest(method: "GET", url: "https://redirect.test/start"))
        XCTAssertEqual(response?.status, 200)
        XCTAssertEqual(RedirectingProtocol.paths, ["/start", "/landed"])
    }
}

/// Answers https://redirect.test/start with a 302 to /landed, and /landed
/// with a 200, recording every path it was asked for.
private final class RedirectingProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var seen: [String] = []

    static func reset() {
        lock.lock()
        seen = []
        lock.unlock()
    }

    static var paths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    override class func canInit(with request: URLRequest) -> Bool {
        return request.url?.host == "redirect.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        guard let url = request.url, let client = client else { return }
        RedirectingProtocol.lock.lock()
        RedirectingProtocol.seen.append(url.path)
        RedirectingProtocol.lock.unlock()
        if url.path == "/start" {
            let target = URL(string: "https://redirect.test/landed")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            // When the redirect is refused the loader keeps this response
            // and its (empty) body as the answer.
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Data("ok".utf8))
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
