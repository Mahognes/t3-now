import Foundation
var failed = 0
func check(_ reply: String, _ want: String?) {
    let got = closingQuestion(reply)
    if got != want { failed += 1; print("FAIL:", reply.debugDescription, "gave", got ?? "nil") }
}
check("All done.\n\nShould I open a pull request?", "Should I open a pull request?")
check("Do you want **both**? It is easy to undo.", "Do you want both?")
check("Fixed. No questions here.", nil)
check("## What changed?\n\nThe cache is gone.", nil)
check("See [docs](https://example.com/a?b=c).", nil)
check("Run this:\n```\nls ?\n```\nThat is all.", nil)
check("Is it slow? " + String(repeating: "Here is a long explanation. ", count: 20), nil)
func same<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    if got != want { failed += 1; print("FAIL:", what, "gave", got) }
}
let limits = """
{"accounts":[{"id":"x:codex","limits":{"windows":[{"label":"Weekly","remainingPercent":0}]}},
{"id":"x:claudeAgent","limits":{"windows":[{"label":"Weekly","remainingPercent":92},{"label":"Fable","remainingPercent":0}]}},
{"id":"x:other","limits":null}]}
"""
same(Wake.emptyProviders(Data(limits.utf8)), ["codex"], "empty providers")
same(Wake.emptyProviders(Data("nonsense".utf8)), [], "unreadable limits")
let answer = #"{"is_error":false,"structured_output":{"threads":[{"n":2,"left":"b"},{"n":2,"left":"again"},{"n":9,"left":"no such"},{"n":0,"left":"no such"}]}}"#
same(Wake.picks(Data(answer.utf8), count: 3)?.map { "\($0.n) \($0.left)" }, ["1 b"], "picks")
same(Wake.picks(Data(#"{"is_error":true}"#.utf8), count: 3) == nil, true, "failed answer")
same(Wake.message(.mandate, "X-choice").contains("X-choice"), true, "mandate message names the decision")
same(Wake.message(.mandate, "x") == Wake.message(.work, "x"), false, "each button has its own message")
print(failed == 0 ? "ok" : "\(failed) failed")
exit(failed == 0 ? 0 : 1)
