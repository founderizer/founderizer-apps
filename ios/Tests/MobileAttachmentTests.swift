import CoreGraphics
import FleetCore
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import FleetMobile

/// The files that the owner sends with a message (owner feature `attachments`). The fixture proves that the phone
/// sends and shows them; these checks prove the rules that must hold before anything travels: what the app takes,
/// what it makes of a picture, what it names a file, and that nothing is shown whose bytes are not the bytes the hub
/// named.
@Suite("The files of a message")
struct MobileAttachmentTests {

    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: 64)

    private func file(_ changes: [String: Any?] = [:]) throws -> MessageAttachment {
        var fields: [String: Any] = ["id": 7, "name": "mockup.png", "mime": "image/png", "size": 412,
                                     "sha256": String(repeating: "a", count: 64), "created": 1000.0]
        for (key, value) in changes {
            if let value { fields[key] = value } else { fields.removeValue(forKey: key) }
        }
        return try JSONDecoder().decode(MessageAttachment.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// A picture of one colour, as the camera and the library give them, in the type that the test needs.
    private func picture(_ type: String, width: Int = 1200, height: Int = 900) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let made = NSMutableData()
        let out = CGImageDestinationCreateWithData(made, type as CFString, 1, nil)!
        CGImageDestinationAddImage(out, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(out))
        return made as Data
    }

    /// **A file has the time that its bytes need on a slow link, a dead connection still ends, and a read still fails
    /// fast** (the voice session's readers, 25 and 26 November 2026). One session for each call gave a file 15 s in
    /// all: a voice note of 3.6 MB on 4G did not go up, and its Try again did not either. The hub of this check holds
    /// each request, and the check looks at which session of the client carries it. An upload or a download that goes
    /// back to the reads' session fails here, so does an upload with the session's 30 s with no data, which end it
    /// while the socket still sends what it holds, and so does a file session without the sample fleet's stand-in,
    /// whose request then never reaches the hub of the check.
    @Test("A file goes up and comes down through the session with the long time limit; a read keeps the short one")
    func fileSession() async throws {
        let client = MobileClient(answering: HeldHub.host, with: HeldHub.self)
        let files = client.sessions.files.configuration, reads = client.sessions.reads.configuration
        // The largest file goes in all on a link of 0.35 Mbit/s, and a connection with no data ends within a minute.
        #expect(Double(MessageAttachment.sizeLimit) / files.timeoutIntervalForResource <= 0.35e6 / 8)
        #expect(files.timeoutIntervalForRequest > reads.timeoutIntervalForRequest && files.timeoutIntervalForRequest <= 60)
        #expect(reads.timeoutIntervalForRequest == 10 && reads.timeoutIntervalForResource == 15)

        let hub = try MobileClient.address("http://\(HeldHub.host):\(HeldHub.port)")
        let bytes = Data(repeating: 7, count: 3_600_000)        // a voice note's size
        let fields: [String: Any] = ["id": 7, "name": "note.txt", "mime": "text/plain", "size": bytes.count,
                                     "sha256": MessageAttachment.digest(bytes), "created": 1000.0]
        let described = try JSONSerialization.data(withJSONObject: fields)
        let file = try JSONDecoder().decode(MessageAttachment.self, from: described)

        let up = try await carrier(of: client, answer: described) {
            _ = try await client.upload(bytes, name: "note.txt", mime: "text/plain", requestID: UUID(),
                                        client: "founderizer-ios/1/check", hub: hub, key: "a-key", database: "gen-1")
        }
        #expect(up.path == "/ui/attachments" && up.files && !up.reads, "the upload went through the reads' session")
        // The socket held 2.75 MiB of an upload in a measurement: they go out with no data that the limit counts, at
        // 0.2 Mbit/s too. A small file's dead connection still ends within a minute.
        #expect(up.idle >= 2.75 * 1_048_576 / (0.2e6 / 8) && up.idle <= files.timeoutIntervalForResource,
                "the upload's limit does not fit what the socket holds")
        #expect(MessageAttachment.uploadIdle(100_000) <= 60)
        let down = try await carrier(of: client, answer: bytes) {
            let got = try await client.attachment(file, hub: hub, key: "a-key", database: "gen-1")
            #expect(got == bytes)
        }
        #expect(down.path == "/ui/attachments/7" && down.files && !down.reads, "the download went through the reads' session")
        let read = try await carrier(of: client, answer: Data("{}".utf8)) {
            _ = try? await client.snapshot(at: hub, key: "a-key", database: "gen-1", etag: nil)
        }
        #expect(read.path == "/ui/mobile" && read.reads && !read.files, "the read went through the files' session")
    }

    /// Starts `call`, whose one request the hub of the check holds, and says which session of `client` carries it and
    /// the request's own limit with no data; then the hub answers `body`, and the call ends.
    private func carrier(of client: MobileClient, answer body: Data, _ call: @escaping @Sendable () async throws -> Void)
        async throws -> (path: String, files: Bool, reads: Bool, idle: TimeInterval) {
        let (arrivals, arrival) = AsyncStream.makeStream(of: HeldHub.Held.self)
        HeldHub.arrival.withLock { $0 = arrival }
        // A call that ends before its request reaches the hub ends the wait too, and the check fails.
        let running = Task { defer { arrival.finish() }; try await call() }
        var next = arrivals.makeAsyncIterator()
        let held = try #require(await next.next()?.hub, "the request did not reach the hub of the check")
        let files = await client.sessions.files.allTasks.contains { $0 === held.task }
        let reads = await client.sessions.reads.allTasks.contains { $0 === held.task }
        held.answer(body)
        try await running.value
        return (held.request.url?.path ?? "", files, reads, held.request.timeoutInterval)
    }
}

/// **A hub that holds each request until the check lets it go** (`MobileAttachmentTests.fileSession`), so that the
/// request's task is still in the session that carries it. It answers on the thread that started the request, as a
/// protocol must. Its address is on this Mac, so a request that it does not take never leaves the Mac.
private final class HeldHub: URLProtocol {
    static let host = "127.0.0.1"
    static let port = 9
    /// The stand-in of one held request, for the check, which reads it from another task.
    struct Held: @unchecked Sendable { let hub: HeldHub }
    static let arrival = Mutex<AsyncStream<Held>.Continuation?>(nil)
    private var thread: Thread?
    private var modes: [String] = []

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host && request.url?.port == port
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        thread = Thread.current
        modes = [(RunLoop.current.currentMode ?? .default).rawValue]
        Self.arrival.withLock { $0 }?.yield(Held(hub: self))
    }
    override func stopLoading() {}

    func answer(_ body: Data) {
        guard let thread else { return }
        perform(#selector(deliver(_:)), on: thread, with: body, waitUntilDone: false, modes: modes)
    }

    @objc private func deliver(_ body: Data) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
