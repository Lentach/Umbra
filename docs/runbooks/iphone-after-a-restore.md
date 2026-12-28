# The iPhone after a restore: a quarter of an hour with the phone in your hand

The one everyday situation that no computer plays for us (the others: `scripts/situations/`). It needs the web app on
an iPhone's home screen, Apple's push service and a locked phone. Twice it has gone wrong for people: after a restore
the notifications stopped, and "Notifications are on" came at every start.

**When:** with a web version that touches `frontend/web/web-push-sw.js`,
`frontend/lib/services/box/box_notifiers.dart`, the switch for notifications, or the restore from the twelve words.

**Never with an account or on a copy of the app that somebody uses.** A restore starts the device from zero; the old
chats on it are gone for good.

**State:** put together on 2026-12-24 from the mistakes we had. Nobody has gone through it as a page yet.

## What you need

- An iPhone with iOS 16.4 or newer that does not have Umbra's web app yet, and a computer.
- Two throwaway accounts, P (the phone) and F (its friend). On the computer, in two browser profiles: both sign in, F
  invites P, P accepts, one text each way. Then P taps "Zablokuj konto" (up to 0.2.151 "Włącz łączenie"; Ustawienia, Urządzenia;
  the browser must have the app installed) and you write down the twelve words. Leave P's browser open for a day: only
  then the copy of the contact list is surely on the server.

## The steps

| # | Do | You should see |
|---|---|---|
| 1 | iPhone: open the site in Safari, "Udostępnij", "Do ekranu początkowego". Open it from the home screen, sign in as P | The page "Przenieś tu swoje konto" (up to 0.2.151 "Połącz to urządzenie") |
| 2 | The twelve words, "Mam frazę odzyskiwania" | Within a minute the app, with F in it. On the computer P is signed out and told why |
| 3 | Ustawienia, "Włącz powiadomienia push", allow | It says that they are on |
| 4 | Lock the phone. F writes three texts, one a minute | One card for each, within about ten seconds |
| 5 | Open the app from the last card | The chat with all three, each once, in order |
| 6 | Swipe the app away and open it again, four times | No card, above all none that says "Notifications are on" |
| 7 | Lock the phone. F writes once more | A card. Safari stops all of them after three pushes that showed none, so this is the step that tells |
| 8 | Answer from the iPhone | F has it, once |
| 9 | The next morning, the app closed: F writes | A card |

## When it is different

Write down the step, the time and what the screen showed. Then: Ustawienia, Prywatność i bezpieczeństwo, hold the shield
until the log appears, Copy. The lines that tell: `PUSH_SW`, `BOX_NOTIFIERS`, `BOX_NOTIFIER_NO_CODE`. Do not try to mend
it by removing the app from the home screen: that throws away what the log would show.
