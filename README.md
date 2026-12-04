# מתקן שפה — Layout Fixer for macOS

[English below](#english)

אפליקציה קטנה וחינמית לשורת התפריט במק, שמתקנת טקסט שנכתב בשפת מקלדת לא נכונה:
`akuo` ← "שלום", `יקךךם` ← "hello".

## שפות

האפליקציה קוראת מהגדרות המערכת אילו מקלדות מותקנות, ומתאימה את עצמה. עם שתי מקלדות אין מה
להגדיר; עם שלוש ומעלה בוחרים צמד בתפריט.

- **נבדקו:** אנגלית עם עברית, רוסית, ערבית או יוונית.
- **שפות עם אלפבית אחר** (אוקראינית, בולגרית, פרסית ועוד): תיקון ידני. ההחלפה האוטומטית פועלת רק אם
  למק יש מילון לשפה.
- **לא נתמך:** שתי שפות עם אותן אותיות (אנגלית וצרפתית), וסינית, יפנית וקוריאנית.

## מה היא עושה

**החלפה אוטומטית תוך כדי הקלדה.** אחרי 3 מילים רצופות שנכתבו בשפה הלא נכונה, כל הרצף
מוחלף לשפה הנכונה ושפת המקלדת מתחלפת, כך שממשיכים להקליד כרגיל.

- `cut bcsue t,` ← "בוא נבדוק את"
- `טםו גם מםא` ← "you do not"
- מילה באנגלית באותיות גדולות באמצע (`akuo DEPLOY kfuk`) נשארת כמו שהיא ולא עוצרת את ההחלפה.
- **⌘Z מיד אחרי ההחלפה** מבטל אותה.
- מילה אחת או שתיים לא מוחלפות לבד. בשבילן יש קיצור מקלדת.
- כבוי אוטומטית בטרמינלים ובעורכי קוד.
- אפשר לכבות ולהדליק מתפריט האפליקציה.

**תיקון ידני: ⌘⇧H**
- בלי לסמן כלום: מתקן בכל השדה רק את המילים שנכתבו בשפה הלא נכונה.
- עם טקסט מסומן: מתקן רק את מה שסומן.

## פרטיות

- הכול רץ על המחשב. אין חיבור לאינטרנט, אין שרת ואין איסוף נתונים.
- הזיהוי נעשה מול בודק האיות המובנה של macOS (עברית ואנגלית).
- שום טקסט לא נשמר. יומן האבחון (`~/Library/Logs/HebrewLayoutFixer.log`) רושם רק
  אירועים ומספרים, למשל "הוחלפו 3 מילים", בלי התוכן עצמו.

## הרשאות

האפליקציה צריכה הרשאת **נגישות** (הגדרות המערכת ← פרטיות ואבטחה ← נגישות) כדי לקרוא
את ההקלדה ולהחליף טקסט באפליקציות אחרות. בהפעלה הראשונה macOS יבקש לאשר.

## התקנה

### בנייה מהקוד (מומלץ)

צריך Xcode או Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/fincat-boop/hebrew-layout-fixer.git
cd hebrew-layout-fixer
./build_app.sh
```

גוררים את `HebrewLayoutFixer.app` לתיקיית Applications ומפעילים.

### הורדה מוכנה

אם יש קובץ מוכן בעמוד ה-Releases: האפליקציה לא חתומה אצל אפל, ולכן macOS יחסום
פתיחה רגילה. בפעם הראשונה: הגדרות המערכת ← פרטיות ואבטחה ← גוללים למטה ← "Open Anyway".

### אחרי עדכון

כברירת מחדל כל בנייה מקבלת חתימה חדשה, ו-macOS מבטל את הרשאת הנגישות: ברשימת
הנגישות מסירים את "מתקן שפה" (−) ומוסיפים מחדש (+).

כדי שזה לא יקרה, מריצים פעם אחת לפני הבנייה:

```bash
./scripts/create-signing-cert.sh
```

הסקריפט יוצר תעודת חתימה מקומית במחזיק המפתחות (macOS יבקש סיסמה). מעכשיו
`build_app.sh` חותם איתה, וההרשאה נשמרת גם אחרי עדכונים. התעודה לא יוצאת מהמחשב.

## דרישות

macOS 12 ומעלה, ושתי מקלדות עם אלפבית שונה.

## התאמה

- קיצור המקלדת: `keyCode` ו-`modifiers` ב-`Sources/HebrewLayoutFixer/HotKeyManager.swift`.
- אפליקציות שבהן ההחלפה האוטומטית כבויה: `excludedBundleIDs` ב-`AutoSwitcher.swift`.
- רגישות הזיהוי: `runLength` ו-`minGibberish` ב-`WordReading.swift`.
- בדיקות: `./scripts/test.sh`.

## רישיון

MIT. חופשי לשימוש, לשינוי ולהפצה.

---

<a id="english"></a>

## English

A small, free macOS menu-bar app that fixes text typed in the wrong keyboard layout:
`ghbdtn` → "привет", `akuo` → "שלום", `руддщ` → "hello".

**Languages.** It reads the keyboards turned on in System Settings, so with two there is nothing to
set up; with three or more, pick a pair in the menu. Tested: English with Hebrew, Russian, Arabic or
Greek. Other alphabets (Ukrainian, Bulgarian, Persian…) get the manual fix, and automatic mode when
macOS has a dictionary for them. Not supported: two languages that share an alphabet
(English/French), and Chinese, Japanese and Korean.

**Automatic mode.** After three consecutive words typed in the wrong layout (each one a
real word once converted, at least two of them gibberish as typed), the whole run is
retyped in the right language and the keyboard layout switches. A word in English capitals in the middle (`akuo DEPLOY kfuk`) is kept as is and doesn't stop
the fix. ⌘Z right after undoes it. One or two words are never changed on their own. Off in terminals and
code editors. Toggle it from the menu.

**Manual fix: ⌘⇧H.** It converts the selected text, or only the wrong-layout words in the field when nothing is selected.

**Privacy.** Everything runs locally: no network access and no data collection. Detection uses
macOS's built-in spell checker. No typed text is stored or logged.

**Permissions.** Needs Accessibility access (System Settings → Privacy & Security →
Accessibility) to read keystrokes and replace text in other apps.

**Build.** Requires Xcode or the Command Line Tools.

```bash
./build_app.sh
```

Then move `HebrewLayoutFixer.app` to Applications. The app is ad-hoc signed (not notarized). For a
downloaded build, use System Settings → Privacy & Security → "Open Anyway". After each
rebuild, remove and re-add the app in the Accessibility list — or run
`./scripts/create-signing-cert.sh` once before building: it creates a local
self-signed code-signing identity, `build_app.sh` signs with it, and the
permission survives rebuilds.

**Requirements.** macOS 12+, with two keyboards that use different alphabets.

**License.** MIT.
