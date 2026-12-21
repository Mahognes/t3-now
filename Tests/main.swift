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
print(failed == 0 ? "ok" : "\(failed) failed")
exit(failed == 0 ? 0 : 1)
