import Flutter
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  func testGopeedTaskEventDecode() {
    let cases: [(String, GopeedTaskEventType)] = [
      ("task.start", .start),
      ("task.progress", .progress),
      ("task.pause", .pause),
      ("task.done", .done),
      ("task.error", .error),
      ("task.delete", .delete),
      ("task.unknown", .other("task.unknown")),
    ]

    for (rawType, expectedType) in cases {
      let payload = "{\"type\":\"\(rawType)\",\"taskId\":\"abc-123\",\"name\":\"Ep 1\",\"error\":\"boom\"}"
      let event = GopeedTaskEvent.decode(payload)
      XCTAssertNotNil(event)
      XCTAssertEqual(event?.type, expectedType)
      XCTAssertEqual(event?.taskID, "abc-123")
      XCTAssertEqual(event?.name, "Ep 1")
      XCTAssertEqual(event?.error, "boom")
    }

    let missingName = GopeedTaskEvent.decode("{\"type\":\"task.start\",\"taskId\":\"id-1\"}")
    XCTAssertEqual(missingName?.name, "Download")
    XCTAssertNil(missingName?.error)

    XCTAssertNil(GopeedTaskEvent.decode("not-json"))
    XCTAssertNil(GopeedTaskEvent.decode("{\"type\":\"task.start\"}"))
  }
}
