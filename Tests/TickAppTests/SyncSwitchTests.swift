import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Only the installed app syncs, through `AppEnvironment.shared`. An environment built
/// without a sync configuration - every test's, unless it hands one a temporary folder -
/// builds no sync engine and queues nothing for another Mac.
@MainActor
final class SyncSwitchTests: XCTestCase {
    func testAnEnvironmentWithoutASyncConfigurationBuildsNoSyncEngineAndQueuesNothing() async throws {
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
