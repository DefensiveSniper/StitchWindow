import Foundation
import StitchWindowCore
import XCTest

final class ShortcutTests: XCTestCase {
    private let commandOption: Shortcut.Modifiers = [.command, .option]

    func testStandardTableCoversBothDigitRows() {
        let slots = ShortcutTable.standard.slots
        XCTAssertEqual(slots.count, 10)
        XCTAssertTrue(slots.allSatisfy { $0?.modifiers == commandOption && $0?.problem == nil })
        XCTAssertEqual(Set(slots.compactMap { $0 }.flatMap(\.keyCodes)).count, 20)
        XCTAssertEqual(slots[0]?.keyCodes, [18, 83])
        XCTAssertEqual(slots[9]?.keyCodes, [29, 82])
    }

    func testKeypadDigitEqualsMainDigit() {
        XCTAssertEqual(Shortcut(keyCode: 85, modifiers: commandOption), Shortcut(keyCode: 20, modifiers: commandOption))
        XCTAssertEqual(Shortcut(keyCode: 40, modifiers: commandOption).keyCodes, [40])
    }

    func testProblems() {
        XCTAssertEqual(Shortcut(keyCode: 40, modifiers: []).problem, .needsModifier)
        XCTAssertEqual(Shortcut(keyCode: 40, modifiers: .shift).problem, .needsModifier)
        XCTAssertNil(Shortcut(keyCode: 96, modifiers: []).problem)
        XCTAssertEqual(Shortcut(keyCode: 8, modifiers: .command).problem, .commonCommand)
        XCTAssertEqual(Shortcut(keyCode: 6, modifiers: [.command, .shift]).problem, .commonCommand)
        XCTAssertNil(Shortcut(keyCode: 8, modifiers: [.command, .control]).problem)
        XCTAssertNil(Shortcut(keyCode: 18, modifiers: .command).problem)
    }

    func testFindsDuplicatesInOtherActions() throws {
        var preferences = Preferences()
        let first = try XCTUnwrap(preferences.shortcuts.slots[0])
        let next = try XCTUnwrap(preferences.cycleShortcuts.next)
        XCTAssertTrue(preferences.shortcutActions.allSatisfy { $0.shortcut.map { $0.problem == nil } == true })
        XCTAssertEqual(Set(preferences.shortcutActions.compactMap(\.shortcut)).count, 12)
        XCTAssertEqual(preferences.action(using: first, except: .position(4)), .position(0))
        XCTAssertEqual(preferences.action(using: first, except: .next), .position(0))
        XCTAssertEqual(preferences.action(using: next, except: .position(0)), .next)
        XCTAssertNil(preferences.action(using: next, except: .next))
        preferences.set(nil, for: .position(0))
        XCTAssertNil(preferences.action(using: first, except: .position(4)))
    }

    func testCycleShortcutsKeepClearedAndCustomValues() throws {
        func decode(_ json: String) throws -> Preferences { try JSONDecoder().decode(Preferences.self, from: Data(json.utf8)) }
        var preferences = Preferences()
        preferences.set(nil, for: .previous)
        preferences.set(Shortcut(keyCode: 40, modifiers: .control), for: .next)
        preferences.cyclesWindows = true
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences)), preferences)
        // 旧配置没有这些字段，单个字段无效时只有它回到默认值。
        XCTAssertEqual(try decode("{}").cycleShortcuts, .standard)
        XCTAssertFalse(try decode("{}").cyclesWindows)
        let partial = try decode(#"{"cycle_shortcuts":{"previous":3,"next":null},"cycles_windows":"yes"}"#)
        XCTAssertEqual(partial.cycleShortcuts, CycleShortcuts(previous: CycleShortcuts.standard.previous, next: nil))
        XCTAssertFalse(partial.cyclesWindows)
    }

    func testPreferencesKeepCustomAndClearedShortcuts() throws {
        var preferences = Preferences()
        preferences.shortcuts.set(Shortcut(keyCode: 40, modifiers: [.control, .shift]), at: 2)
        preferences.shortcuts.set(nil, at: 5)
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(decoded, preferences)
        // 早期版本没有这个字段；数量不足时用默认值补齐。
        let old = try JSONDecoder().decode(Preferences.self, from: Data("{\"theme\":\"dark\"}".utf8))
        XCTAssertEqual(old.shortcuts, .standard)
        let short = try JSONDecoder().decode(Preferences.self, from: Data("{\"shortcuts\":[null]}".utf8))
        XCTAssertNil(short.shortcuts.slots[0])
        XCTAssertEqual(short.shortcuts.slots.dropFirst(), ShortcutTable.standard.slots.dropFirst())
    }
}
