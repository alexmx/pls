import Foundation
import PlsCore
import Testing

/// A request runs without asking when an earlier run succeeded with exactly the same values: there's nothing new to
/// check. With the model off a request picks by words, which is enough to reach the review.
@Suite(.timeLimit(.minutes(1)))
struct RepeatedRequestTests {
    private let pls: BuiltPls

    init() throws {
        self.pls = try BuiltPls()
        try pls.write("greet.sh", """
        #!/bin/zsh
        # @pls.description: Greet someone
        # @pls.param name: string = world
        echo "hello $PLS_NAME"
        """, executable: true)
    }

    @Test func aRequestThatRanBeforeRunsWithoutAsking() async throws {
        let first = try await pls.runInTerminal(
            ["greet"], answering: [(after: "Which one?", typing: "1\n"), (after: "Run?", typing: "y")]
        )
        #expect(first.output.contains("hello world"))

        let second = try await pls.runInTerminal(["greet"], typing: "1\n", after: "Which one?")
        #expect(second.status == 0)
        #expect(!second.output.contains("Run?"))
        #expect(second.output.contains("(greet)\u{1B}[0m  name=world  \u{1B}[2m(same as an earlier run)\u{1B}[0m"))
        #expect(second.output.contains("hello world"))
    }

    @Test func otherValuesOrAFailedRunStillAsk() async throws {
        try record("greet", ["name": "alex"])
        try record("greet", ["name": "world"], exit: 1)
        let result = try await pls.runInTerminal(
            ["greet"], answering: [(after: "Which one?", typing: "1\n"), (after: "Run?", typing: "n")]
        )
        #expect(result.output.contains("Run?"))
        #expect(!result.output.contains("hello"))
    }

    @Test func anAutomationThatAsksStillAsks() async throws {
        try pls.write("careful.sh", """
        #!/bin/zsh
        # @pls.description: Careful thing
        # @pls.confirm: true
        echo ran
        """, executable: true)
        try record("careful", [:])
        let result = try await pls.runInTerminal(
            ["careful"], answering: [(after: "Which one?", typing: "1\n"), (after: "Run?", typing: "n")]
        )
        #expect(result.output.contains("Run?"))
        #expect(!result.output.contains("ran"))
    }

    private func record(_ id: String, _ params: [String: String], exit: Int32 = 0) throws {
        try HistoryStore(file: pls.home.appending(path: "history.jsonl")).append(HistoryEntry(
            at: Date(), id: id, params: params, chosen: Array(params.keys), via: .run, exit: exit, seconds: 0.1
        ))
    }
}
