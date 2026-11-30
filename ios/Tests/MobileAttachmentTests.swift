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

    @Test("Only the types the hub takes are offered, by their own extension")
    func types() throws {
        #expect(MessageAttachment.mime(forName: "shot.PNG") == "image/png")
        #expect(MessageAttachment.mime(forName: "a.jpeg") == "image/jpeg")
        #expect(MessageAttachment.mime(forName: "notes.md") == "text/markdown")
        #expect(MessageAttachment.mime(forName: "rows.csv") == "text/csv")
        #expect(MessageAttachment.mime(forName: "run.sh") == nil)
        #expect(MessageAttachment.mime(forName: "photo.heic") == nil)
        #expect(MessageAttachment.types.count == 10)
        #expect(MessageAttachment.perMessage == 4)
        #expect(MessageAttachment.sizeLimit == 25 * 1024 * 1024)
    }

    @Test("A name travels as the hub keeps it: no path, no strange letter, the right end")
    func names() {
        #expect(MessageAttachment.safeName("mockup.png", mime: "image/png") == "mockup.png")
        #expect(MessageAttachment.safeName("../../etc/passwd", mime: "text/plain") == "__.._etc_passwd.txt")
        #expect(MessageAttachment.safeName("", mime: "application/pdf") == "file.pdf")
        #expect(MessageAttachment.safeName("note", mime: "text/plain") == "note.txt")
        #expect(MessageAttachment.safeName("Trip to Köln.pdf", mime: "application/pdf") == "Trip to K_ln.pdf")
        #expect(MessageAttachment.safeName(String(repeating: "x", count: 200), mime: "image/png").count <= 84)
    }

    @Test("A PNG goes as it is; another picture becomes a JPEG that is small enough to send")
    func pictures() throws {
        let kept = try MessageAttachment.imageForSending(try picture("public.png"))
        #expect(kept.mime == "image/png")
        let made = try MessageAttachment.imageForSending(try picture("public.tiff", width: 4000, height: 3000))
        #expect(made.mime == "image/jpeg")
        #expect(made.data.starts(with: [0xFF, 0xD8, 0xFF]))
        #expect(made.data.count < 25 * 1024 * 1024)
        let source = CGImageSourceCreateWithData(made.data as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
        #expect(props[kCGImagePropertyPixelWidth] as! Int == 2048)
        #expect(throws: (any Error).self) { try MessageAttachment.imageForSending(Data()) }
        #expect(throws: (any Error).self) { try MessageAttachment.imageForSending(Data("not a picture".utf8)) }
    }

    @Test("A thumbnail is drawn for a picture and for nothing else")
    func thumbnails() throws {
        #expect(MessageAttachment.thumbnail(try picture("public.png"), maxPixels: 64)?.width == 64)
        #expect(MessageAttachment.thumbnail(Data("plain words".utf8)) == nil)
    }

    @Test("Nothing is shown whose bytes are not the bytes the hub named")
    func bytes() throws {
        let item = try file(["size": png.count, "sha256": MessageAttachment.digest(png)])
        try item.validate()
        #expect(item.matches(png))
        #expect(!item.matches(png + Data([0])))
        #expect(!(try file(["size": png.count, "sha256": String(repeating: "b", count: 64)]).matches(png)))
    }

    @Test("A file that the hub describes in another way is refused")
    func metadata() throws {
        #expect(throws: (any Error).self) { try file(["id": 0]).validate() }
        // a type token of any kind is a file that the apps open (CHAT-APPS.md 8.1); one that is no type token is not
        #expect(throws: (any Error).self) { try file(["mime": "Application/X-SH"]).validate() }
        #expect(throws: (any Error).self) { try file(["size": 0]).validate() }
        #expect(throws: (any Error).self) { try file(["size": 26 * 1024 * 1024]).validate() }
        #expect(throws: (any Error).self) { try file(["sha256": "ABCD"]).validate() }
        #expect(throws: (any Error).self) { try file(["sha256": String(repeating: "A", count: 64)]).validate() }
        #expect(throws: (any Error).self) { try file(["created": 0.0]).validate() }
    }

    @Test("A message carries the numbers of its files, and a request keeps them across a launch")
    func request() throws {
        let hub = try #require(try? MobileClient.address("http://127.0.0.1:8765"))
        let sending = PendingRequest(hub: hub, database: "gen-1", client: "founderizer-ios/1/x", recipient: "studio",
                                     attachments: [3, 4], text: "Look at this.")
        let body = try JSONSerialization.jsonObject(with: sending.body()) as! [String: Any]
        #expect(body["attachments"] as! [Int] == [3, 4])
        #expect(body["text"] as! String == "Look at this.")
        let again = try JSONDecoder().decode(PendingRequest.self, from: JSONEncoder().encode(sending))
        #expect(again.attachments == [3, 4])
        // A request that an older version of the app saved carries no files and is still read.
        var older = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sending)) as! [String: Any]
        older.removeValue(forKey: "attachments")
        let old = try JSONDecoder().decode(PendingRequest.self,
                                           from: JSONSerialization.data(withJSONObject: older))
        #expect(old.attachments.isEmpty)
        #expect(try JSONSerialization.jsonObject(with: old.body()) as! [String: Any] as? [String: AnyHashable] != nil)
        #expect(!(try JSONSerialization.jsonObject(with: old.body()) as! [String: Any]).keys.contains("attachments"))
    }

    @Test("A receipt confirms a message only when it names the same files")
    func receipt() throws {
        let hub = try #require(try? MobileClient.address("http://127.0.0.1:8765"))
        let sending = PendingRequest(hub: hub, database: "gen-1", client: "c", recipient: "studio",
                                     attachments: [3], text: "Look.")
        func receipt(_ files: [Int]?) throws -> SendReceipt {
            var fields: [String: Any] = ["ok": true, "request_id": sending.requestID.uuidString.lowercased(),
                                         "event_id": 9, "created": 1.0, "replayed": false, "client": "c",
                                         "recipient": "studio"]
            if let files { fields["attachments"] = files }
            return try JSONDecoder().decode(SendReceipt.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        #expect(try receipt([3]).matches(sending))
        #expect(try !receipt([3, 4]).matches(sending))
        #expect(try !receipt([]).matches(sending))
        // A hub without the feature says nothing about files, so a message that carries one is never confirmed by it.
        #expect(try !receipt(nil).matches(sending))
    }

    @Test("The chat page reads the files of a message, and takes none when the hub names none")
    func chatItems() throws {
        func item(_ files: Any?) throws -> MobileChatItem {
            var fields: [String: Any] = ["kind": "message", "ts": 10.0, "id": "r-1", "text": "Look.",
                                         "client": "founderizer-ios/1/x"]
            if let files { fields["attachments"] = files }
            return try JSONDecoder().decode(MobileChatItem.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let carried = try item([["id": 3, "name": "a.png", "mime": "image/png", "size": 10,
                                 "sha256": String(repeating: "a", count: 64), "created": 1.0]])
        #expect(carried.attachments.map(\.id) == [3])
        #expect(carried.attachments[0].isImage)
        #expect(try item(nil).attachments.isEmpty)
        #expect(try item([]).attachments.isEmpty)
    }

    @Test("The size of a file is said in the owner's words")
    func sizes() throws {
        #expect(try file(["size": 900]).sizeWords == "900 B")
        #expect(try file(["size": 412 * 1024]).sizeWords == "412 KB")
        // The number as the phone writes numbers (fix round 2, B13): "3.5 MB" in English, "3,5 MB" where a comma is the
        // decimal mark.
        #expect(try file(["size": 3 * 1024 * 1024 + 512 * 1024]).sizeWords ==
                3.5.formatted(.number.precision(.fractionLength(1))) + " MB")
        #expect(try file(["mime": "application/pdf", "name": "a.pdf"]).symbol == "doc.richtext")
        #expect(try file(["mime": "application/zip", "name": "a.zip"]).symbol == "doc.zipper")
        #expect(try file().symbol == "photo")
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
