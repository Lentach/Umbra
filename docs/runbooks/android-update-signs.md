# After an Android update: what a person may see, what it is, what next

Read from the code of 0.2.137 (`f37ad5fd`), 2026-12-24; what was driven says so. For whoever answers somebody who has just updated. The texts are the app's Polish ones.

**Never, whatever stands there:** uninstall, "Wyczyść dane", "Rozpocznij reset", "Kontynuuj bez słów (nowe klucze)", "Usuń dane i wyloguj". And no sign-in by hand before the line is found below.
**Ask first:** the exact words (a screenshot of a release app is black on purpose: photograph the screen with another phone); did it stand there BEFORE the update; is the internet on?
**Harmless in every case:** close the app (swipe it away) and open it again, once.

So a person who tests a version looks at four things before the update: the line above the list, if there is one; the newest and the oldest message of one long chat; one old photo and one old voice note; a red message.

## The way to the update, page by page

Android 11 with Chrome 83, walked by taps on the live link, 2026-12-24, with 0.2.137 and again with 0.2.140, and from the line in the app with 0.2.151, 2026-12-26: the same pages. The phone spoke English, a Polish one shows its own words; a newer Chrome may word its first page differently, and a maker's Android may add a page.

**Chrome 83 asks its question only when it was never used before:** once used, it loads the file, closes the tab with the question in it, and nothing goes on (2026-12-29, twice). For a play: `pm clear com.android.chrome` first. Chrome 133 on Android 16 asks nothing (the same day, loaded, not installed there): new, it says "File downloaded" with "Open"; used, with another tab open, it shows its page "Downloads" with the file's name.

| Where | What stands there | Tap |
|---|---|---|
| In Umbra, one line above the chats | "Nowa wersja aplikacji", the number, "Pobierz", a small arrow. "Później" and "Nie odinstalowuj aplikacji" stand only behind the arrow | "Pobierz" |
| Chrome, only if it was never used on this phone | "Welcome to Chrome", then "Turn on sync?" | "Accept & continue", "No thanks" |
| Chrome | "This type of file can harm your device. Do you want to keep umbra-….apk anyway?" | OK |
| Chrome, bar below | "umbra-….apk. Open" | Open |
| Only the first time | "For your security, your phone is not allowed to install unknown apps from this source." | Settings, the switch "Allow from this source", back |
| Android | "Do you want to install an update to this existing application? Your existing data will not be lost." | Install |
| Android | "App installed." | Open |

**On a real phone, in Polish** (a Xiaomi with Android 11 and MIUI 12.5, the Chrome of today, 2026-12-26, from 0.2.145 to 0.2.151):

| Where | What stands there | Tap |
|---|---|---|
| Android, only when the web version is installed on the phone as well | "Otwórz w aplikacji": Umbra, Chrome, "Zapamiętaj mój wybór", "Anuluj" | "Chrome", without the tick |
| Chrome | "Plik może być szkodliwy. Czy mimo to chcesz pobrać plik „umbra-….apk” (56,58 MB) z fireplace.ignorelist.com?" | "Pobierz mimo to" |
| Chrome, its page "Pobrane pliki" instead of a bar below | The file's name on top | The name |
| Android | "Czy chcesz zainstalować aktualizację posiadanej aplikacji? Dotychczasowe dane nie zostaną utracone." | "Zainstaluj" |
| Google Play Protect | "Zalecane skanowanie aplikacji. Play Protect nie zna tej aplikacji. Aby chronić urządzenie i dane, wyślij tę aplikację do Google na potrzeby skanowania pod kątem bezpieczeństwa." Below: "Więcej szczegółów", "Skanuj aplikację", "Nie instaluj aplikacji" | "Skanuj aplikację": the file goes to Google, it is public anyway |
| The same, 9 s later | "Ta aplikacja wygląda bezpiecznie. Możesz ją zainstalować" | "Zainstaluj" |
| Android | "Aplikacja została zainstalowana." | "Otwórz" |
| Xiaomi's own page over it, with an advertisement | "Bezpieczna. Nie wykryto zagrożeń" | "Uruchom", at the very bottom |

**Play Protect's page looks like a "no" and is none.** By its own words it comes for an app Google does not know. Seen once, on this phone; whether everybody meets it is not known.

Then the chats stand there, still signed in, and the line is gone. The line comes at a start of the app or right after a sign-in, not while the app is open.

- **Always "Open" in Chrome, or Chrome's notification with the file's name. Never the Files app:** a tap on the file there does nothing at all (Android 11, on a Xiaomi and on an emulator; that app never asks for the right to install).
- At the word "uninstall" or "odinstaluj": stop.

## A whole screen instead of the chats

| Words | What it is | History still there? | Next |
|---|---|---|---|
| "Wpisz kod" | The passcode, as always | Yes | Type it. Never "Nie pamiętasz kodu?" |
| Only the honeycomb | Still starting; it waits at most 20 s for the server | Yes | A minute, then open again |
| Sign-in form with "Nie udało się odczytać sesji. Uruchom aplikację ponownie." | The phone's key store gave no answer; nothing was changed | Yes | Open again; still there: restart the phone |
| Sign-in form with "Ten telefon usunięto z konta." or "Twoje konto otwarto na innym telefonie za pomocą 12 słów." (up to 0.2.153: "To urządzenie usunięto z konta. …", "Konto przywrócono na innym urządzeniu. …") | The server ended this device, not the update | Yes | What happened on the other devices? |
| Sign-in form without such a line | The login is gone. Keys and history are kept apart from it | Very probably | On the account's MAIN device a sign-in with name and password brings everything back (driven on Android 11). A second device, linked with an app up to 0.2.153, lands on "Przenieś tu swoje konto" |
| "Sprawdzam klucze tego urządzenia…" | No keys found here, and the server could not be asked | Unclear | Internet? "Spróbuj ponownie" is harmless |
| "Przenieś tu swoje konto" (up to 0.2.153: "Połącz to urządzenie") | No usable keys on this phone | Unclear | Open again once. Then the 12 words, then a history copy if there is one. Never "Rozpocznij reset" without a decision |
| "Wpisz 12 słów, aby zachować klucze" | The same for an account that has its 12 words but never turned the account's lock on ("Zabezpiecz konto — włącz blokadę"); the server keeps its keys encrypted with the words | Unclear | The 12 words bring the old keys back and no friend is asked about a new key; on a NEW phone the friends' messages do not arrive afterwards (#522) |
| "Lokalna pamięć tego urządzenia została utracona" | The only certain sign: the store's key was gone, the file was made anew. It comes after the two screens above | **No.** Contacts come back by themselves | Nothing gets worse by waiting. With a history copy: "Kontynuuj", then Ustawienia, Prywatność i bezpieczeństwo, read the file in there. The button "Przywróć z kopii" on this page opens nothing (#526) |

## The list is there, but

| What | What it is | Next |
|---|---|---|
| Red: "Nie można otworzyć zaszyfrowanej pamięci tego urządzenia, …" | The store did not open this time. The file is not touched, everything is still there | One tap on the line only opens it again. Then open the app again, then restart the phone. Still there: the log, which `stage` |
| Red: "Twoje kontakty nie mają kopii zapasowej. …" | The server has no copy of the contacts | Harmless, any day |
| Red: "Urządzenie „…” nie było używane od 30 dni. …" | A linked device is silent | Harmless, any day |
| Grey: "Zabezpiecz konto — …" | Asks for the 12 words or the lock | Harmless |
| Names only, the chats empty | Started without a network (driven, 0.2.132 too) | A few seconds after the network everything is there |
| "Brak czatów", no red line, network on | The store is open and empty; never seen | Stop. The log: `CONTENT_DB_RECREATED`? |
| An unread number higher than expected | A friend with a new key has messages waiting | Open the chat |

**The red lines look alike.** "A red line" alone says nothing: ask for the words.

## In a chat

| What | What it is | Next |
|---|---|---|
| "… pisze z nowego urządzenia lub przeglądarki. Dotknij, aby odebrać." | The friend has a new key | One tap; not the update |
| ONE message "Nie można odczytać tej wiadomości na tym urządzeniu." | That one is lost | Was it so before? Note it, go on |
| MANY old ones so, or "Ta wiadomość nie jest już przechowywana na tym urządzeniu." | A key of the store is gone; the bytes stay | Stop. The log: `CONTENT_KEY_LOST`, `CONTENT_RECORDS_UNREADABLE`, how many `rows` |
| "Nie udało się załadować obrazu", "Nie udało się wczytać dźwięku" | The file is not on the phone, and after 14 days not on the server either; or no network | Did THIS one open before the update? Yes: stop. No: not the update |
| A red message, "Ponów" | Not sent. A long upload can end so although the file is up: the short message behind it found no connection in that second | One tap; it goes out once (driven, on a real phone too) |
| The typing field stands in the middle, and there is no keyboard | A fault of Flutter, cured in 0.2.140 (program §10, row 60) | Which version? Below 0.2.140: tap into the field, close the keyboard, take the update. From 0.2.140 on: the same tap, and note the Android and the last three things they did; it should not happen any more |
| "Nie wysłano: klucze bezpieczeństwa tego kontaktu się zmieniły. …" | The friend has a new key | The red warning in that chat; not the update |
| One tick although it was read | The two have read receipts set differently (program §10, row 55) | Nothing |

**No notification while the app is closed:** did it come before the update? Some makers' Android closes apps in the background (Xiaomi: "Autostart" on, no battery limit [INFERENCE]). It is no reason to go back.

**A notification that stays although everything is read** is old and harmless up to 0.2.145 (program §10, row 61): swipe it away. In a version with #462 the card goes by itself some seconds after everything is read, so one that stays there is a new fault (only a sign-out still leaves it, #461).

## The app's log

"Ustawienia", "Prywatność i bezpieczeństwo", hold the shield, "E2E Diagnostic Log", "Full raw log". Behind one of the whole screens above it cannot be reached. It keeps 80 lines, so a missing line proves nothing.

- `CONTENT_STORE_UNAVAILABLE` with `stage`: `db-key`, `inventory`, `empty-enumeration` = the phone's key store gives no answer, a restart of the phone can help. `db-open` = the file does not open with its key: leave it, it needs a repair on top. `mint`, `arm`, `meta` = a new key could not be stored.
- `ROTATION_RETRY` = the cleaning up after a deletion is put off; no loss. With `stage: read` a page of the store is damaged (program §10, row 35): no stored message is lost, but new ones may not be saved until the next start. Make a history copy, and never give that phone an older store (`messaging-refactor-archive/release-0.2.137/way-back.md`).
- A real loss: `CONTENT_KEY_LOST`, `CONTENT_RECORDS_UNREADABLE`, `CONTENT_DB_RECREATED`, `CONTACTS_DESTROYED`.
- `AUTH_TOKENS_UNREADABLE` = the login could not be read; nothing was changed.

## Android's own words before the app opens [INFERENCE: they differ from phone to phone]

| Words | What it is | Next |
|---|---|---|
| A warning about unknown apps or sources | Normal for a file that is not from the shop | Allow it for this browser |
| "Aplikacja nie została zainstalowana" | Android refused; the old app is untouched | Room on the phone? Load the file again. Does it speak of a conflict: the app there is another build, stop |
| "Wystąpił problem podczas analizowania pakietu" | The download is not complete | Delete the file, load it again |
