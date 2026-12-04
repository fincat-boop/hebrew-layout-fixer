// Run: scripts/test.sh — checks the word decisions against macOS's real dictionaries.
import Foundation

var failures = 0
func check(_ name: String, _ got: String, _ want: String) {
    if got != want { failures += 1 }
    print(got == want ? "ok  " : "FAIL", name, got == want ? "" : "\n      got:  \(got)\n      want: \(want)")
}
let layouts = KeyboardLayout.installed(all: true)
func pair(_ a: String, _ b: String) -> LayoutPair {
    func find(_ name: String) -> KeyboardLayout { layouts.first { $0.id == "com.apple.keylayout." + name }! }
    return LayoutPair(find(a), find(b))!
}
var current = pair("ABC", "Hebrew")
func use(_ name: String) {
    current = pair("ABC", name)
    check("— \(name) dictionaries", "\(current.dictionaries.areReliable)", "true")
}
func manual(_ text: String, _ want: String, force: Bool = false) {
    check("⌘⇧H  \(text)", SmartConverter.convert(text, pair: current, force: force) { current.reading(for: $0) }.text, want)
}
func auto(_ text: String, _ want: String?) {
    let fix = current.fix(for: text.components(separatedBy: " "))
    check("auto \(text)", fix?.converted.joined(separator: " ") ?? "-", want ?? "-")
}
/// Types `text` on the other layout's keys and expects both fixes to bring it back.
func roundTrip(_ text: String) {
    let direction = current.detectDirection(for: text)!
    let typed = current.convert(text, direction)
    manual(typed, text)
    auto(typed, text)
}
let englishTexts = ["please send me the report", "hello my friend how are you", "the backbone of spotify dropbox vercel",
                    "i want a plan", "to go do it", "we have to check this again tomorrow morning"]

use("Hebrew")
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

use("Russian")
roundTrip("привет как дела сегодня")
roundTrip("я хочу проверить это завтра")
roundTrip("Привет я люблю Москву")
roundTrip("hello how are you today")
manual("привет rfr дела сегодня", "привет как дела сегодня")
manual("проверь сайт example.ru сегодня", "проверь сайт example.ru сегодня")
manual("проверь API сегодня", "проверь API сегодня")
auto("привет как дела сегодня", nil)
englishTexts.forEach { auto($0, nil); manual($0, $0) }

for name in ["Arabic", "ArabicPC"] {
    use(name)
    roundTrip("مرحبا كيف حالك اليوم")
    roundTrip("أريد أن أذهب غدا")
    roundTrip("لا أعرف ماذا أفعل")
    roundTrip("hello how are you today")
    roundTrip("the big brown night job")
    manual("مرحبا كيف حالك اليوم", "مرحبا كيف حالك اليوم")
    auto("مرحبا كيف حالك اليوم", nil)
    // "to go do it" also spells four real Arabic words, so the manual fix converts it.
    englishTexts.forEach { auto($0, nil); if $0 != "to go do it" { manual($0, $0) } }
}

use("Greek")
roundTrip("καλημέρα τι κάνεις σήμερα")
roundTrip("θέλω να πάω σπίτι")
roundTrip("hello how are you today")
auto("καλημέρα τι κάνεις σήμερα", nil)
englishTexts.forEach { auto($0, nil); manual($0, $0) }

// No dictionary on every Mac: the manual fix converts the whole field.
current = pair("ABC", "Ukrainian-PC")
manual("ghbdsn zr cghfdb", "привіт як справи")
check("English/French has no pair", "\(LayoutPair(layouts.first { $0.id.hasSuffix(".ABC") }!, layouts.first { $0.id.hasSuffix(".French") }!) == nil)", "true")

print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
