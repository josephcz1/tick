import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Until slice 4a of the sync plan switches sync on, the app Joseph runs every day must
/// build no sync engine and queue nothing for another Mac, even though the code for it
/// ships in every build before then.
@MainActor
final class SyncSwitchTests: XCTestCase {
    func testTheAppBuildsNoSyncEngineAndQueuesNothing() async throws {
        let database = try TaskDatabase.inMemory()
        let environment = AppEnvironment(openDatabase: { database }, session: nil)
        await environment.load()
        XCTAssertNil(environment.store.syncReplica)

        environment.controller.captureText = "buy milk"
        environment.controller.perform(.commitCapture(verbatim: false))
        try await environment.store.flush()

        XCTAssertEqual(try database.loadAll().map(\.title), ["buy milk"])
        XCTAssertEqual(try database.loadOutbox(), [])
        XCTAssertEqual(try database.loadSyncState(), SyncState())
        XCTAssertNil(try database.loadClock())
    }
}
