import Foundation
import XCTest
@testable import OpenFlowSidecar

final class ProtocolTests: XCTestCase {
    func testDecodeInit() throws {
        let json = """
        {"type":"init","settings":{"hotkey":{"keycode":61,"modifiers":0,"mode":"pushToTalk"},"model":"openai_whisper-base.en","maxRecordingSeconds":60,"historyEnabled":true,"showRecordingHud":true},"dictionary":[],"modelName":"openai_whisper-base.en","downloadBase":"/tmp/m"}
        """
        let decoded = IPC.decode(line: json)
        XCTAssertNotNil(decoded)
        if case .initial(let settings, let dict, let name, let base, let paused) = decoded {
            XCTAssertEqual(settings.hotkey.keycode, 61)
            XCTAssertEqual(settings.hotkey.mode, .pushToTalk)
            XCTAssertEqual(dict.count, 0)
            XCTAssertEqual(name, "openai_whisper-base.en")
            XCTAssertEqual(base, "/tmp/m")
            XCTAssertFalse(paused)
        } else {
            XCTFail("not an init")
        }
    }

    func testDecodeShutdown() {
        XCTAssertNotNil(IPC.decode(line: "{\"type\":\"shutdown\"}"))
    }

    func testDecodePauseAndRecordingLimit() {
        guard case .setPaused(true) = IPC.decode(line: #"{"type":"setPaused","paused":true}"#) else {
            return XCTFail("Expected pause command")
        }
        guard case .setRecordingLimit(15) = IPC.decode(line: #"{"type":"setRecordingLimit","seconds":15}"#) else {
            return XCTFail("Expected a 15-second limit")
        }
    }

    func testEncodeNamedModelFailure() throws {
        let data = try JSONEncoder().encode(Incoming.modelFailed(name: "whisper", message: "Unavailable"))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(payload, ["type": "model.failed", "name": "whisper", "message": "Unavailable"])
    }

    func testDecodeUnknownIsNil() {
        XCTAssertNil(IPC.decode(line: "{\"type\":\"nope\"}"))
    }
}
