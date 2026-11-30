import Foundation
import MVFoundation
import Testing
@testable import MVCommands

@MainActor
private final class Recorder {
    var enabled = true
    var calls: [[String: JSONValue]?] = []
}

@MainActor
struct CommandRegistryTests {
    @Test func performsOnlyRegisteredAndEnabledCommands() async throws {
        let registry = CommandRegistry()
        let recorder = Recorder()
        let next = CommandID("page.next")
        registry.register(
            CommandDescriptor(id: next, title: "下一页", category: "page"),
            isEnabled: { _ in recorder.enabled },
            perform: { _, arguments in recorder.calls.append(arguments) }
        )
        let context = CommandContext(scope: .viewer)
        try await registry.perform(next, arguments: ["count": .number(2)], context: context)
        #expect(recorder.calls == [["count": .number(2)]])

        recorder.enabled = false
        #expect(!registry.isEnabled(next, context: context))
        await #expect(throws: CommandError.disabled(next)) {
            try await registry.perform(next, arguments: nil, context: context)
        }
        await #expect(throws: CommandError.unknownCommand(CommandID("none"))) {
            try await registry.perform(CommandID("none"), arguments: nil, context: context)
        }
    }

    @Test func registeringAgainReplacesTheHandlerAndKeepsTheOrder() async throws {
        let registry = CommandRegistry()
        let recorder = Recorder()
        let first = CommandID("a")
        let second = CommandID("b")
        registry.register(CommandDescriptor(id: first, title: "A", category: "x"), isEnabled: { _ in true }, perform: { _, _ in recorder.calls.append(["v": .number(1)]) })
        registry.register(CommandDescriptor(id: second, title: "B", category: "x"), isEnabled: { _ in true }, perform: { _, _ in })
        registry.register(CommandDescriptor(id: first, title: "A", category: "x"), isEnabled: { _ in true }, perform: { _, _ in recorder.calls.append(["v": .number(2)]) })
        try await registry.perform(first, arguments: nil, context: CommandContext(scope: .global))
        #expect(recorder.calls == [["v": .number(2)]])
        #expect(registry.descriptors().map(\.id) == [first, second])
    }

    @Test func unregisterScriptCommands() async throws {
        let registry = CommandRegistry()
        let first = CommandDescriptor(id: CommandID("script.first"), title: .init("first"), category: "script", verbatimTitle: "原始标题")
        let second = CommandDescriptor(id: CommandID("script.second"), title: .init("second"), category: "script")
        registry.register(first, isEnabled: { _ in true }, perform: { _, _ in })
        registry.register(second, isEnabled: { _ in true }, perform: { _, _ in })
        registry.unregister(first.id)
        registry.unregister(first.id)
        #expect(registry.descriptors().map(\.id) == [second.id])
        await #expect(throws: CommandError.unknownCommand(first.id)) {
            try await registry.perform(first.id, arguments: nil, context: CommandContext(scope: .global))
        }
        registry.register(first, isEnabled: { _ in true }, perform: { _, _ in })
        #expect(registry.descriptors().map(\.id) == [second.id, first.id])
        #expect(registry.descriptors().last?.verbatimTitle == "原始标题")
    }
}

/// keybindings.json 中命令是字符串，修饰键是位掩码。
@Test func bindingJSONUsesPlainValues() throws {
    let binding = KeyBinding(sequence: [KeyChord("a", modifiers: [.command, .shift])], command: CommandID("file.open"), arguments: ["new": .bool(true)])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let json = String(decoding: try encoder.encode(binding), as: UTF8.self)
    #expect(json == #"{"arguments":{"new":true},"command":"file.open","scope":"global","sequence":[{"key":"a","modifiers":9}]}"#)
    #expect(try JSONDecoder().decode(KeyBinding.self, from: Data(json.utf8)) == binding)
}
