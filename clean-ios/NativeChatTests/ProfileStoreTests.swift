import Foundation
import XCTest
@testable import OpenMind

final class ProfileStoreTests: XCTestCase {
    private let address = "https://models.example:9443/team/v1/chat/completions"

    private func fixture(_ key: String, _ model: String) throws -> PersonalProvider {
        try XCTUnwrap(PersonalProvider.parse(address, model: model, bearer: key, allowPending: true))
    }

    func testReadLegacyAndSaveCurrentModelWithoutDuplicatingAccount() throws {
        let legacy = #"{"address":"https://models.example:9443/team/v1/chat/completions","model":"old","bearer":"fixture-a"}"#
        var store = try XCTUnwrap(ProviderProfiles.read(legacy))
        XCTAssertTrue(store == ProviderProfiles.read(legacy))
        XCTAssertEqual(store.current?.model, "old")
        XCTAssertTrue(try store.updateModel(fixture("fixture-a", "new")))
        let updated = try XCTUnwrap(ProviderProfiles.read(store.encoded()))
        XCTAssertEqual(updated.current?.model, "new")
        XCTAssertEqual(updated.profiles.count, 1)
        XCTAssertEqual(updated.activeID, store.activeID)
    }

    func testTwoKeysOneEndpointRestoreOnlyTheirOwnSelection() throws {
        var store = ProviderProfiles()
        let first = try fixture("fixture-a", "first")
        let second = try fixture("fixture-b", "second")
        XCTAssertTrue(store.activate(nil, name: "Work", provider: first))
        let firstID = try XCTUnwrap(store.activeID)
        XCTAssertTrue(store.activate(nil, name: "Personal", provider: second))
        let secondID = try XCTUnwrap(store.activeID)
        XCTAssertFalse(try store.updateModel(fixture("fixture-a", "stale")))
        XCTAssertTrue(try store.updateModel(fixture("fixture-b", "second-updated")))
        XCTAssertTrue(store.activate(firstID, name: "Work", provider: first))
        let restored = try XCTUnwrap(ProviderProfiles.read(store.encoded()))
        XCTAssertEqual(restored.current?.model, "first")
        XCTAssertEqual(restored.profile(secondID)?.provider.model, "second-updated")
        XCTAssertEqual(restored.profiles.map(\.name), ["Work", "Personal"])
    }

    func testClearingReplacementRestoresSavedKeyOnlyForSameProfileAndAddress() throws {
        var store = ProviderProfiles()
        XCTAssertTrue(try store.activate(nil, name: "", provider: fixture("fixture-a", "first")))
        let id = try XCTUnwrap(store.activeID)
        XCTAssertEqual(store.token(for: id, chat: address, input: "fixture-b"), "fixture-b")
        XCTAssertEqual(store.token(for: id, chat: address, input: ""), "fixture-a")
        XCTAssertTrue(store.token(for: id, chat: address, input: " ").isEmpty)
        XCTAssertTrue(store.token(for: nil, chat: address, input: "").isEmpty)
        XCTAssertTrue(store.token(for: id, chat: address.replacingOccurrences(of: "team", with: "other"), input: "").isEmpty)
        XCTAssertTrue(store.token(for: id, chat: address.replacingOccurrences(of: ":9443", with: ""), input: "").isEmpty)
        XCTAssertTrue(store.token(for: id, chat: address.replacingOccurrences(of: "chat/completions", with: "messages"), input: "").isEmpty)
        XCTAssertTrue(try store.activate(id, name: "Replacement", provider: fixture("fixture-b", "")))
        XCTAssertEqual(store.current?.model, "")
        XCTAssertFalse(try store.updateModel(fixture("fixture-a", "stale")))
        XCTAssertEqual(store.profiles.count, 1)
    }

    func testOneKeyCanServeTwoExplicitURIsWithoutCrossingModels() throws {
        var store = ProviderProfiles()
        let first = try fixture("shared-fixture", "team-chat")
        let second = try XCTUnwrap(PersonalProvider.parse("https://models.example:9443/other/v1/messages",
                                                        model: "other-chat", bearer: "shared-fixture"))
        XCTAssertTrue(store.activate(nil, name: "Team", provider: first))
        let firstID = try XCTUnwrap(store.activeID)
        XCTAssertTrue(store.activate(nil, name: "Other", provider: second))
        XCTAssertFalse(store.updateModel(first))
        XCTAssertTrue(store.token(for: firstID, chat: second.endpoint.absoluteString, input: "").isEmpty)
        XCTAssertEqual(store.current?.model, "other-chat")
        XCTAssertEqual(store.profile(firstID)?.provider.model, "team-chat")
    }

    func testRemovalNeverPromotesAnotherAccount() throws {
        var store = ProviderProfiles()
        XCTAssertTrue(try store.activate(nil, name: "", provider: fixture("fixture-a", "first")))
        let firstID = try XCTUnwrap(store.activeID)
        XCTAssertTrue(try store.activate(nil, name: "", provider: fixture("fixture-b", "second")))
        let secondID = try XCTUnwrap(store.activeID)
        var other = store
        other.remove(firstID)
        XCTAssertEqual(other.current?.model, "second")
        store.remove(secondID)
        let restored = try XCTUnwrap(ProviderProfiles.read(store.encoded()))
        XCTAssertNil(restored.current)
        XCTAssertEqual(restored.profiles.count, 1)
        XCTAssertTrue(restored.token(for: secondID, chat: address, input: "").isEmpty)
        XCTAssertFalse(try store.activate(secondID, name: "", provider: fixture("fixture-b", "stale")))
        XCTAssertTrue(try store.activate(firstID, name: "", provider: fixture("fixture-a", "first")))
    }

    func testCorruptOrUnsupportedStoreCannotBecomeAnotherAccount() throws {
        XCTAssertNil(ProviderProfiles.read("broken"))
        XCTAssertNil(ProviderProfiles.read(#"{"version":42,"profiles":[]}"#))
        XCTAssertNil(ProviderProfiles.read(#"{"version":1,"profiles":[],"activeID":"01020304-0506-0708-090A-0B0C0D0E0F10"}"#))
        XCTAssertNil(ProviderProfiles.read(#"{"address":"http://models.example/v1/messages","model":"old","bearer":"fixture"}"#))
        var store = ProviderProfiles()
        XCTAssertFalse(try store.activate(nil, name: String(repeating: "x", count: 61), provider: fixture("fixture", "")))
        XCTAssertTrue(try store.activate(nil, name: "Work", provider: fixture("fixture", "first")))
        XCTAssertFalse(try store.activate(nil, name: "Copy", provider: fixture("fixture", "second")))
        XCTAssertEqual(store.current?.model, "first")
    }
}
