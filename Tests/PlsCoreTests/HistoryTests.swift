import Foundation
@testable import PlsCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct HistoryTests {
    @Test func appendsAndReadsBackNewestFirst() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "state/nested/history.jsonl"))
        try store.append(makeEntry("a", params: ["port": "3000"], chosen: ["port"]))
        try store.append(makeEntry("b", exit: 3))
        try store.append(makeEntry("c", via: .again))

        #expect(store.recent(10).map(\.id) == ["c", "b", "a"])
        #expect(store.recent(2).map(\.id) == ["c", "b"])
        #expect(store.recent(10).last == makeEntry("a", params: ["port": "3000"], chosen: ["port"]))
    }

    @Test func storesOneReadableLinePerRun() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        try store.append(makeEntry("kill-port", params: ["port": "3000"], chosen: ["port"]))
        let text = try String(contentsOf: store.file, encoding: .utf8)
        #expect(text == """
        {"at":"2027-01-15T08:00:00Z","chosen":["port"],"exit":0,"id":"kill-port","params":{"port":"3000"},\
        "seconds":0.12,"via":"run"}
        
        """)
    }

    @Test func skipsLinesItCantRead() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        try store.append(makeEntry("a"))
        let handle = try FileHandle(forWritingTo: store.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n{\"id\":\"half\"}\n".utf8))
        try handle.close()
        try store.append(makeEntry("b"))

        #expect(store.recent(10).map(\.id) == ["b", "a"])
    }

    @Test func invalidUTF8OnOneLineSkipsOnlyThatLine() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        try store.append(makeEntry("a"))
        try appendRaw(Data([0xFF, 0xFE]) + Data(" junk\n".utf8), to: store.file)
        try store.append(makeEntry("b"))
        #expect(store.recent(10).map(\.id) == ["b", "a"])
    }

    /// JSONEncoder leaves U+2028/U+2029/U+0085 unescaped; they must not split a line.
    @Test func unicodeLineSeparatorsInValuesSurvive() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        let entry = makeEntry("echo", params: ["msg": "a\u{2028}b\u{2029}c\u{85}d"], chosen: ["msg"])
        try store.append(makeEntry("before"))
        try store.append(entry)
        #expect(store.recent(1) == [entry])
    }

    /// A line cut off by a failed write must not swallow the next entry.
    @Test func appendAfterATruncatedLineStartsAFreshLine() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        try store.append(makeEntry("a"))
        try appendRaw(Data(#"{"id":"cut off"#.utf8), to: store.file)
        try store.append(makeEntry("b"))
        #expect(store.recent(10).map(\.id) == ["b", "a"])
    }

    private func appendRaw(_ data: Data, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
    }

    @Test func missingFileIsEmptyHistory() {
        #expect(HistoryStore(file: URL(filePath: "/nonexistent/history.jsonl")).recent(5).isEmpty)
    }

    @Test func unwritableFileIsAnError() throws {
        let home = try TempHome()
        let file = home.url.appending(path: "history.jsonl")
        try Data().write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        #expect(throws: HistoryStore.WriteError.self) { try HistoryStore(file: file).append(makeEntry("a")) }
    }

    @Test func entryFromABindingMarksChosenValues() throws {
        let automation = try makeAutomation(
            "compress", params: "folder: path = ~/Desktop", "quality: int = 80", "note: string?"
        )
        var binding = try ParamBinder.bind(automation, arguments: ["--quality", "60"])
        try binding.supply("hi", for: automation.params[2], source: .prompted)
        let at = Date(timeIntervalSince1970: 0)

        let entry = HistoryEntry(binding, via: .run, exit: 2, seconds: 1.5, at: at)

        #expect(entry == HistoryEntry(
            at: at, id: "compress", params: ["folder": "~/Desktop", "quality": "60", "note": "hi"],
            chosen: ["note", "quality"], via: .run, exit: 2, seconds: 1.5
        ))
    }

    @Test func requestRunKeepsTheWords() throws {
        let automation = try makeAutomation("kill-port", params: "port: int")
        let binding = ParamBinder.bind(automation, request: "free up port 3000", values: ["port": "3000"])
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))

        try store.append(HistoryEntry(binding, via: .request, exit: 0, seconds: 0, at: Date(timeIntervalSince1970: 0)))

        let line = try String(contentsOf: store.file, encoding: .utf8)
        #expect(line.contains(#""request":"free up port 3000""#))
        #expect(line.contains(#""via":"request""#))
        #expect(store.recent(1).first?.request == "free up port 3000")
    }

    @Test func requestRunsRecordWhetherThePlanWasEdited() throws {
        let automation = try makeAutomation("a", params: "port: int")
        var binding = ParamBinder.bind(automation, request: "r", values: ["port": "1"])
        #expect(HistoryEntry(binding, via: .request, exit: 0, seconds: 0, at: Date()).edited == false)
        try binding.edit("2", for: automation.params[0])
        let entry = HistoryEntry(binding, via: .request, exit: 0, seconds: 0, at: Date())
        #expect(entry.edited == true)
        #expect(entry.chosenValues == ["port": "2"])
        #expect(HistoryEntry(binding, via: .run, exit: 0, seconds: 0, at: Date()).edited == nil)
    }

    @Test func wordsAreRecordedOnlyForRequests() throws {
        let automation = try makeAutomation("a")
        let binding = ParamBinder.bind(automation, request: "do a", values: [:])
        #expect(HistoryEntry(binding, via: .run, exit: 0, seconds: 0, at: Date()).request == nil)
    }

    @Test func runsWithoutARequestLeaveTheKeyOut() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        try store.append(makeEntry("a"))
        #expect(try !String(contentsOf: store.file, encoding: .utf8).contains("request"))
        #expect(store.recent(1).first?.request == nil)
    }

    @Test func chosenValuesLeaveOutDefaults() {
        let entry = makeEntry("a", params: ["folder": "~/Desktop", "quality": "60"], chosen: ["quality"])
        #expect(entry.chosenValues == ["quality": "60"])
    }

    @Test func locationFollowsPlsHomeThenXDGStateHome() {
        #expect(HistoryStore.defaultFile(environment: ["PLS_HOME": "/tmp/p", "XDG_STATE_HOME": "/tmp/s"]).path
            == "/tmp/p/history.jsonl")
        #expect(HistoryStore.defaultFile(environment: ["XDG_STATE_HOME": "/tmp/s"]).path
            == "/tmp/s/pls/history.jsonl")
        #expect(HistoryStore.defaultFile(environment: [:]).path.hasSuffix("/.local/state/pls/history.jsonl"))
    }

    @Test func countsSuccessfulRunsWithTheSameValues() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        let automation = try makeAutomation("compress", params: "folder: path = ~/Desktop", "quality: int = 80")
        let binding = ParamBinder.bind(automation, request: "compress at 60", values: ["quality": "60"])
        #expect(store.successfulRuns(like: binding) == 0)

        let same = ["folder": "~/Desktop", "quality": "60"]
        try store.append(makeEntry("compress", params: same, chosen: ["quality"], via: .request))
        try store.append(makeEntry("compress", params: same, chosen: ["folder", "quality"]))
        // Another value, a value missing, a failed run, another automation.
        try store.append(makeEntry("compress", params: ["folder": "~/Desktop", "quality": "70"]))
        try store.append(makeEntry("compress", params: ["quality": "60"]))
        try store.append(makeEntry("compress", params: same, exit: 1))
        try store.append(makeEntry("resize", params: same))

        #expect(store.successfulRuns(like: binding) == 2)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ReplayTests {
    @Test func replaysChosenValuesAndRecomputesDefaults() throws {
        let automation = try makeAutomation(
            "compress", params: "folder: path = ~/Desktop", "quality: int(1...100) = 80"
        )
        // Last run used folder=~/Old as a default; the default has since changed to ~/Desktop.
        let entry = makeEntry("compress", params: ["folder": "~/Old", "quality": "60"], chosen: ["quality"])

        let binding = try ParamBinder.replay(entry.chosenValues, for: automation)

        #expect(binding.values == [
            "folder": BoundValue("~/Desktop", .defaultValue),
            "quality": BoundValue("60", .repeated)
        ])
    }

    @Test func dropsParamsTheAutomationNoLongerHas() throws {
        let automation = try makeAutomation("a", params: "kept: string")
        let entry = makeEntry("a", params: ["kept": "x", "gone": "y"], chosen: ["gone", "kept"])
        #expect(try ParamBinder.replay(entry.chosenValues, for: automation).values == ["kept": BoundValue(
            "x",
            .repeated
        )])
    }

    @Test func leavesNewRequiredParamsMissing() throws {
        let automation = try makeAutomation("a", params: "old: string", "new: int")
        let binding = try ParamBinder.replay(["old": "x"], for: automation)
        #expect(binding.missing.map(\.name) == ["new"])
    }

    @Test func storedValueThatNoLongerFitsIsAnError() throws {
        let automation = try makeAutomation("a", params: "quality: int(1...50)")
        let entry = makeEntry("a", params: ["quality": "80"], chosen: ["quality"])
        #expect(throws: BindingError("quality: 80 is outside 1...50")) {
            try ParamBinder.replay(entry.chosenValues, for: automation)
        }
    }

    @Test func replayingARequestDoesntRepeatTheWords() throws {
        let automation = try makeAutomation("a", params: "port: int")
        let binding = try ParamBinder.replay(["port": "1"], for: automation)
        #expect(HistoryEntry(binding, via: .again, exit: 0, seconds: 0, at: Date()).request == nil)
    }

    @Test func repeatedValuesStayChosenInTheNextEntry() throws {
        let automation = try makeAutomation("a", params: "port: int")
        let binding = try ParamBinder.replay(["port": "1"], for: automation)
        let next = HistoryEntry(binding, via: .again, exit: 0, seconds: 0, at: Date())
        #expect(next.chosen == ["port"])
    }

    // MARK: replaying the last run

    private func library(_ home: TempHome, _ scripts: [String: String]) throws -> Library {
        for (file, content) in scripts {
            try home.write(file, content)
        }
        return Library.load(home: home.url)
    }

    @Test func replayLastRepeatsTheNewestRun() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        try store.append(makeEntry("greet", params: ["name": "Old"], chosen: ["name"]))
        try store.append(makeEntry("greet", params: ["name": "Ana"], chosen: ["name"]))
        let library = try library(home, ["greet.sh": "# @pls.param name: string\n"])

        #expect(try store.replayLast(in: library).values == ["name": BoundValue("Ana", .repeated)])
    }

    @Test func replayLastFailures() throws {
        let home = try TempHome()
        let store = HistoryStore(file: home.url.appending(path: "history.jsonl"))
        let library = try library(home, [
            "small.sh": "# @pls.param n: int(1...5)\n",
            "broken.sh": "# @pls.param n: nope\n"
        ])

        #expect(throws: ReplayError.noHistory) { try store.replayLast(in: library) }
        try store.append(makeEntry("deleted"))
        #expect(throws: ReplayError.automationGone(id: "deleted", hasProblems: false)) {
            try store.replayLast(in: library)
        }
        try store.append(makeEntry("broken"))
        #expect(throws: ReplayError.automationGone(id: "broken", hasProblems: true)) {
            try store.replayLast(in: library)
        }
        try store.append(makeEntry("small", params: ["n": "9"], chosen: ["n"]))
        #expect(throws: ReplayError.valueNoLongerFits(id: "small", BindingError("n: 9 is outside 1...5"))) {
            try store.replayLast(in: library)
        }
    }
}
