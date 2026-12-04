// Run: scripts/test.sh — checks the word decisions against macOS's real dictionaries.
import Foundation

var failures = 0
func check(_ name: String, _ got: String, _ want: String) {
    if got != want { failures += 1 }
    print(got == want ? "ok  " : "FAIL", name, got == want ? "" : "\n      got:  \(got)\n      want: \(want)")
}
func manual(_ text: String, _ want: String, force: Bool = false) {
    check("⌘⇧H  \(text)", SmartConverter.convert(text, force: force) { AutoSwitcher.reading(for: $0) }.text, want)
}
func auto(_ text: String, _ want: String?) {
    let fix = AutoSwitcher.fix(for: text.components(separatedBy: " "))
    check("auto \(text)", fix?.converted.joined(separator: " ") ?? "-", want ?? "-")
}

manual("akuo", "שלום")
manual("יקךךם", "hello")
manual("akuo nv eurv", "שלום מה קורה")
manual("שלום מה קורה איתך היום", "שלום מה קורה איתך היום") // pressed right after an auto-fix
manual("akuo מה קורה איתך היום", "שלום מה קורה איתך היום") // leftover before the fixed words
manual("תבדוק בבקשה את הדף vzv", "תבדוק בבקשה את הדף הזה")
manual("תעלה את הקוד ל API של spotify cceav", "תעלה את הקוד ל API של spotify בבקשה")
manual("שלום, תבדוק את example.co.il עכשיו", "שלום, תבדוק את example.co.il עכשיו")
manual("kשלום מה קורה", "לשלום מה קורה")
manual("please send me the report today", "please send me the report today")
manual("שורה ראשונה\n\nakuo  nv", "שורה ראשונה\n\nשלום  מה")
manual("hello world", "hello world")
manual("שלום עולם", "akuo guko", force: true)
auto("cut bcsue t,", "בוא נבדוק את")
auto("טםו גם מםא", "you do not")
auto("akuo DEPLOY kfuk nv", "שלום DEPLOY לכול מה")
auto("tbh rumv kcsue", "אני רוצה לבדוק")
auto("vhh tjkh nv eurv", "היי אחלי מה קורה")
auto("i want a plan", nil)
auto("to go do it", nil)
auto("re the new report", nil)
auto("please send me the report", nil)
auto("שלום מה קורה איתך", nil)
auto("hello my friend how are you", nil)
auto("the backbone of spotify dropbox vercel", nil)
exit(failures == 0 ? 0 : 1)
