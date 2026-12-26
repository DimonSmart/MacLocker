import Foundation
import XCTest
@testable import MacLockerCore

final class ProtocolTests: XCTestCase {
    let pair = PairingInfo.generate(deviceId: UUID(), deviceName: "Home Mac", accountId: "child", accountName: "Child")

    func testQRRoundTripAndValidation() throws {
        XCTAssertEqual(try PairingInfo.parse(pair.qrString()), pair)
        XCTAssertThrowsError(try PairingInfo.parse("unrelated://value"))
        XCTAssertThrowsError(try PairingInfo.parse("maclocker:v1:not-base64!"))
    }

    func testEncryptionAndDirection() throws {
        let request = Request(type: .lock, accountId: pair.accountId, durationSeconds: 300, expectedRevision: 0)
        let packet = try SecureWire.seal(request, clientId: pair.clientId, secret: pair.secret, direction: .request)
        XCTAssertEqual(try SecureWire.clientId(in: packet), pair.clientId)
        XCTAssertEqual(try SecureWire.open(Request.self, packet: packet, secret: pair.secret, direction: .request), request)
        XCTAssertNotEqual(packet, try SecureWire.seal(request, clientId: pair.clientId, secret: pair.secret, direction: .request))
        XCTAssertThrowsError(try SecureWire.open(Request.self, packet: packet, secret: pair.secret, direction: .reply))
        XCTAssertThrowsError(try SecureWire.open(Request.self, packet: packet, secret: Data(repeating: 1, count: 32), direction: .request))
        for index in [1, 16, 20, packet.count - 1] {
            var tampered = packet
            tampered[index] ^= 0x40
            XCTAssertThrowsError(try SecureWire.open(Request.self, packet: tampered, secret: pair.secret, direction: .request))
        }
    }

    func testFrameChunksAndCoalescedPackets() throws {
        let a = Data((0..<250).map(UInt8.init))
        let b = Data(repeating: 0xCA, count: 65_536)
        let all = try FrameCodec.frame(a) + FrameCodec.frame(b)
        for size in [1, 3, 20, 185, 4096, all.count] {
            var codec = FrameCodec()
            var result: [Data] = []
            for n in stride(from: 0, to: all.count, by: size) {
                result += try codec.append(Data(all[n..<min(n + size, all.count)]))
            }
            XCTAssertEqual(result, [a, b])
        }
    }

    func testOversizedAndEmptyFrameRejected() throws {
        var codec = FrameCodec()
        XCTAssertThrowsError(try codec.append(Data([0, 1, 0, 1])))
        XCTAssertThrowsError(try codec.append(Data([0, 0, 0, 0])))
        XCTAssertThrowsError(try FrameCodec.frame(Data()))
        XCTAssertThrowsError(try FrameCodec.frame(Data(repeating: 0, count: 65537)))
    }

    func testResponseWireRoundTrip() throws {
        let status = AccountStatus(accountId: "child", accountName: "Child", revision: 1, lockedUntil: Date(), enforcement: .simulation)
        let reply = Reply(requestId: UUID(), status: status, capabilities: Capabilities())
        let packet = try SecureWire.seal(reply, clientId: pair.clientId, secret: pair.secret, direction: .reply)
        XCTAssertEqual(try SecureWire.open(Reply.self, packet: packet, secret: pair.secret, direction: .reply), reply)
    }
}
