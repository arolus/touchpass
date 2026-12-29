# TouchPass — ввод пароля по Touch ID

Живёт в статус-баре. Выбираешь «Ввести пароль» → прикладываешь палец → сохранённый
пароль печатается в **активное окно** эмуляцией клавиатуры + Enter.

Исходный кейс — локскрин удалённого Mac в окне Screen Sharing: VNC-сессия рвётся,
экран лочится, и каждый реконнект начинается с ручного ввода пароля. Но приложение
не знает и не проверяет, куда печатает: подойдёт любое поле ввода пароля.

Раньше был компаньоном [LidGuard](../lidguard) (тот лочит удалённый Mac) — теперь
самостоятельный: по сети ни с чем не общается.

## Как работает

Два пути к вводу:

- **Авто при подключении к Screen Sharing** (по умолчанию включено) — приложение
  следит за окнами клиента Screen Sharing и, как только открывается **новое** окно
  удалённого экрана (новое подключение), после настраиваемой паузы (по умолчанию
  1,2 с) само поднимает Touch ID. Приложил палец — пароль ввёлся. Реконнект = новое
  окно = снова сработает; пока окно живо, повторно не пристаёт. Печатает только
  если окно Screen Sharing всё ещё активно. Галка и поле паузы — в окне настройки
  (пауза 0–10 с; поле активно только при включённом автовводе).
- **Вручную** — меню в статус-баре → **«Ввести пароль»** (для любого поля, не
  только Screen Sharing).
- **Copy** — «Скопировать пароль» right below: Touch ID → the password goes to the
  clipboard (marked concealed, wiped after 45 s unless something else was copied);
  needs no Accessibility.

Дальше одинаково:

1. Промпт Touch ID — гейт к паролю (`LAContext`), без отпечатка Keychain его не отдаст.
2. Пароль печатается в активное окно (`CGEvent`, посимвольно) + Enter.

Определение подключения — по появлению нового **окна удалённого экрана** процесса
Screen Sharing. Опрашиваются окна через Accessibility раз в секунду и различаются
по роли: окно экрана — обычное окно (`AXStandardWindow`) с заголовком = именем
удалённой машины; диалоги («Select Screen Sharing Type», «Connect to», список
«All Connections») имеют роль `AXSheet`/`AXDialog` либо служебный заголовок и
игнорируются. Раньше фильтр был по размеру окна — диалог выбора типа соединения
проходил и давал ложный промпт; роль это чинит.

Что именно на экране (поле пароля или нет) приложение **не** распознаёт — окно
Screen Sharing это видеопоток, у него нет доступного интерфейса; поэтому триггер —
сам факт нового подключения.

**Сон и блокировка экрана.** Во сне и на локскрине окна Screen Sharing пропадают из
списка AX, а при пробуждении пересоздаются с новыми window-id — из-за этого открытие
крышки выглядело как новое подключение и сразу поднимало Touch ID. Теперь пока экран
заблокирован или система спит, база окон не трогается (состояние спрашивается у
системы напрямую, а не только по уведомлениям), а первые ~3 с после пробуждения —
«тихий период»: база перечитывается, но ввод не предлагается.

Символы шлются **настоящими keycode'ами** (символ → клавиша + Shift/Option считается
из ASCII-раскладки через `UCKeyTranslate`), а не через `keyboardSetUnicodeString`:
клиент Screen Sharing юникод-строку события выбрасывает и передаёт на удалённую
машину только keycode — с `virtualKey: 0` там получалось «aaaa…» (нулевой keycode =
клавиша «A»).

keycode интерпретируется **активной** раскладкой, поэтому при русской раскладке
буква «a» превратилась бы в «ф». На время ввода TouchPass временно переключает
раскладку на латинскую (`TISCopyCurrentASCIICapableKeyboardInputSource`) и
возвращает прежнюю сразу после.

**Перед вызовом переключись в нужное поле** — фокус не проверяется, пароль уйдёт
туда, где курсор (события идут в системный фокус, как с реальной клавиатуры).
После Touch ID — пауза 0,4 с, чтобы фокус вернулся из промпта биометрии в целевое окно.

## 2FA codes (OTP)

TouchPass also stands in for an authenticator app. Menu layout:

```
OTP → WordPress.org → rmcalculator → Ввести код      Touch ID → typed + Enter, and copied
                                   → Backup Codes…   Touch ID → view / edit / copy
                                   → Move ▸          folders · No Folder · New Folder…
                                   → Remove…         confirm + Touch ID
                    → Rename…                         the accounts stay in it
                    → Remove                          the folder only: its accounts move to the top
    → (accounts outside folders, same submenu)
    → Scan QR Code… · Add Manually… · Add Folder…
```

«Ввести код» types the current code into the focused field + Enter (the same
keystroke path, layout switch included, as «Ввести пароль») and copies it as a
fallback (wiped after 45 s unless something else was copied). A code with under
3 s left is not typed — TouchPass waits for the next one. The code is not shown
in the menu on purpose: drawing it would read the key without Touch ID.

Adding an account (OTP submenu):

- **Scan QR Code…** — checks the **clipboard first** (since 1.4.2): a screenshot of
  the QR code (Cmd-Ctrl-Shift-4, select the code), a copied image, an image file
  copied in Finder, or an `otpauth://` link copied as text is used right away, and
  the clipboard is cleared afterwards. An image without a 2FA code gets its own
  alert («No 2FA QR code in the clipboard image») with a «Scan the Screen» button.
  **Google Authenticator export** (since 1.4.3): an `otpauth-migration://` QR code
  (Authenticator → Transfer accounts → Export), on the clipboard or on screen,
  imports all its TOTP accounts at once. The alert lists them and asks once. Each
  account is saved as "Issuer: account" in the issuer's folder. Names TouchPass
  already has are left as they are, never overwritten. HOTP and MD5 accounts are
  listed as not imported. A large export comes as several QR codes, and the final
  alert says which one was read and asks for the rest.
  Parser: `GoogleAuthMigration` in TouchPassCore (protobuf
  MigrationPayload, with tests).
  Before 1.4.2 the screen was scanned first when Screen Recording was allowed, and
  a clipboard screenshot did not work for the owner on November 29, 2026.
  With nothing on the clipboard the QR code is read straight off the screen
  (ScreenCaptureKit + Vision; the capture stays in memory). That needs **Screen
  Recording**; the first time, the dialog offers «Allow…». The decision is
  `classifyClipboard` in TouchPassCore, with tests. The otpauth label fills in the name
  ("WordPress.org: alice") and the issuer the folder; digits, period and
  algorithm (SHA-1/256/512) are honored.
- **Add Manually…** — the text key the site shows under its QR code (base32,
  spaces and dashes are fine) or the whole `otpauth://` link.

After saving, the current code is shown and copied, and «Type It» types it into
the field that was focused before — to finish the site's "enter the code" step.

- **Folders:** the save dialog has a folder field (pick or type a new name;
  defaults to the issuer); Move in an account's menu changes it later, with no
  Touch ID. Inside a folder "WordPress.org: alice" shows as "alice". A folder
  with accounts comes from the items themselves (so it syncs with them);
  «Add Folder…» also remembers empty ones, in UserDefaults on this Mac.

Storage: one Keychain item per account — service `com.arsidian.touchpass.otp`,
account = the menu name, data = JSON (key, algorithm, digits, period, issuer,
backup codes), folder = the item's comment attribute. No files, and no keys or
codes in the log.

- **Team-signed build** (the releases): the items are synchronizable items in
  the data-protection keychain, access group `K8ZZA5DA72.com.arsidian.touchpass`
  — **iCloud Keychain** carries them to the person's other Macs and brings them
  back on a new one (iCloud Keychain must be on in System Settings → Apple ID).
- **Ad-hoc build** (no certificate on the machine): macOS refuses the access
  group, so they stay in this Mac's login keychain (`WhenUnlockedThisDeviceOnly`).
  `touchpass --status` says which one is in use.

The password item (`com.arsidian.touchpass` / `password`) is separate, stays on
this Mac and is untouched.

Permissions: Accessibility (typing, as before) and Screen Recording (only for
scanning off the screen). With the team signature they survive updates; an
ad-hoc build drops them with every rebuild.

Tests: `swift test` — TOTP against the RFC 6238 vectors (SHA-1/256/512), base32,
otpauth:// parsing and the folder layout (`Sources/TouchPassCore`, no AppKit).
`touchpass --otp-selftest` does a Keychain round trip with a throwaway account
(save, list, folder, read, code, delete) and touches no other item.

## Signing, releases and auto-update

Releases are signed with the **ARSIDIAN Developer ID** (team `K8ZZA5DA72`), with
the provisioning profile `assets/TouchPass.provisionprofile` embedded and the
entitlements in `assets/TouchPass.entitlements`, and notarized. That gives a
stable identity: Accessibility / Screen Recording grants and Keychain access
survive updates, and the 2FA items can sync through iCloud Keychain.
`build.sh` signs this way whenever the certificate and the profile are present
(`TOUCHPASS_ADHOC=1` forces ad-hoc), otherwise falls back to ad-hoc.

Auto-update works like Translit's: the dotfiles workflow `publish-touchpass`
mirrors `tools/touchpass` to the public repo
[arolus/touchpass](https://github.com/arolus/touchpass), and the installed app
(`~/Applications/TouchPass.app` only) checks `releases/latest` 30 s after start
and every 6 hours, downloads `TouchPass.app.zip` and swaps itself, then
restarts. Menu: «Auto-update» toggle, «Check for Updates» / «Update to X». A
background update waits while a TouchPass window or dialog is open. A
team-signed app installs only a release signed by the same team, so a
tampered release cannot replace it.
Since 1.4.3 the check adds a cache-busting `?t=<unix time>`: right after 1.4.2 was
published on November 29, 2026, GitHub's edge served the old redirect (to v1.4.1)
for a few minutes, and «Check for Updates» reported "up to date".

Releasing (maintainer's Mac; the certificate never goes to CI — the mirror's CI
only runs the tests):

```sh
./build.sh --bump            # VERSION is never bumped by a plain build
git commit … && git push     # publish-touchpass mirrors the source
./release.sh                 # build, sign, notarize, wait for the mirror, gh release create
```

Signing setup on the maintainer's Mac: the identity is in a dedicated keychain
`~/.appstoreconnect/developer-id/signing.keychain-db` (codesign in a background
session cannot use the login keychain without the login password); its random
password is the login keychain item `com.arsidian.signing-keychain`. To rebuild
it (new Mac), from that folder: `security create-keychain -p "$PW" signing.keychain-db`,
`security import DeveloperIDG2CA.cer`, `devid.key` (`-T /usr/bin/codesign`) and
`devid.cer` into it, `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW"`,
then store `$PW` under that service. The certificate itself (Developer ID
Application G2, expires 2027-11-14) can be re-issued only by the Account Holder
on developer.apple.com; the profile is regenerated through the ASC API
(`MAC_APP_DIRECT` for bundle ID `com.arsidian.touchpass`).

First switch from an ad-hoc build to a signed one: grant Accessibility once
more, and the login keychain asks once for the password item («Always Allow»);
2FA accounts saved by an ad-hoc build stay in the local keychain and are not
moved to iCloud — re-add them.

## Безопасность

- Пароль — в Keychain (`WhenUnlockedThisDeviceOnly`, не синхронизируется); каждое
  чтение за явным гейтом Touch ID (`LAContext`). Secure-Enclave-привязка
  (`.biometryCurrentSet`) не используется — она требует платной подписи с Team ID
  (ad-hoc-инструмент без неё получает `errSecMissingEntitlement`).
- Ввод только по явной команде из меню — сам по себе не печатает никогда.
- Обратная сторона простоты: активное окно не проверяется. Вызовешь при открытом
  чате — пароль уйдёт в чат.

## Установка

```sh
# Either the signed release: download TouchPass.app.zip from
# https://github.com/arolus/touchpass/releases/latest, unzip, open.
# Or from source:
cd ~/Projects/dotfiles/tools/touchpass
./build.sh                 # соберёт TouchPass.app
open TouchPass.app         # дальше окно готовности всё поставит само
```

Приложение **устанавливает себя само**. Окно ведёт по шагам, и установка —
обязательный **пре-шаг**: пока приложение не в Программах, кроме кнопки
«Установить» в окне ничего нет.

1. **Установить в Программы** — копирует себя в `~/Applications`, включает автозапуск
   (LaunchAgent `com.arsidian.touchpass`) и перезапускается уже оттуда. Только
   после этого в окне появляются остальные пункты.
2. **Разрешить доступ к клавиатуре** — поднимает системное окошко «Запретить /
   Открыть Системные настройки»; галка в окне загорается сама, как только включишь
   TouchPass в списке (окно опрашивает статус раз в секунду). После установки —
   пауза ~2,5 с перед запросом: сразу после копирования macOS ещё не
   проиндексировала бандл, и в списке «Универсального доступа» его бы не было.
   Кнопка сначала сбрасывает протухшую запись TCC (ad-hoc подпись меняется каждой
   сборкой — иначе тумблер висит «включён, но не работает»).
3. **Сохранить пароль** — ляжет в Keychain этого Mac, читается только по Touch ID.
   «Сохранить» активна только когда в поле что-то введено. Тут же галка
   **«Предлагать ввод при подключении к Screen Sharing»** — автоввод (см. выше).

Галка «Запускать при входе» переключает автозапуск отдельно (виден после установки).

Почему установка идёт первой и блокирует остальное: macOS привязывает права
Accessibility к **пути** бандла. Выдай их копии в Загрузках — после переноса в
Программы они слетят. Поэтому шаги 2–3 просто не показываются, пока приложение
не встало на своё постоянное место.

`install.sh` (собирает + ставит из командной строки) остаётся для разработки —
для обычного использования он больше не нужен.

## Команды

```sh
touchpass                # запустить (окно готовности, если не всё настроено)
touchpass --agent        # фоновый режим (из LaunchAgent)
touchpass --status       # версия, установка, автозапуск, права, пароль, фронт-окно
touchpass --version      # версия
touchpass --otp-selftest # Keychain round trip for 2FA with a throwaway account
```

## Encrypted DNS

Menu «Encrypted DNS: On/Off» sends all DNS queries to Google over HTTPS
(`https://8.8.8.8/dns-query`; servers 8.8.8.8, 8.8.4.4, 2001:4860:4860::8888,
2001:4860:4860::8844). Why: the ISP (Uzbektelekom, and Mobiuz through the same
gateway) drops plain DNS queries for some names, e.g. Instagram's CDN hosts, whatever
resolver they go to. The URL is an IP because `dns.google` is blocked by DNS and by
TLS SNI. Google rather than Cloudflare: Google passes ECS, so CDNs answer with nearby
(Tashkent) nodes, while Cloudflare serves from Warsaw.

How it works: `NEDNSSettingsManager` (entitlement
`com.apple.developer.networking.networkextension = [dns-settings]`, in the Developer ID
profile since 1.4). The first click saves the configuration; macOS then wants it enabled
by hand, once: System Settings → Network → Filters (bottom of the list; "VPN & Filters"
on macOS 15) → «TouchPass Encrypted DNS (Google)». It is not in the top-level VPN section,
which is where `com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension` lands, so the
hint's button opens the Network pane (1.4.1). After that the item only swaps the configuration's on-demand rule (connect =
on, disconnect = off). The state ↔ rule mapping is `TouchPassCore/EncryptedDNS.swift`,
covered by tests. From a terminal: `TouchPass.app/Contents/MacOS/touchpass --dns
status|on|off|remove`.

Not verified yet (as of November 14, 2026): that swapping the rule never asks for approval
again, and that Tailscale MagicDNS names (`*.tail8c380a.ts.net`) still resolve with it
on. If they do not, `matchDomains` cannot exclude them; turn the item off.

## Safari extension

`SafariExtension/` is a web extension embedded in the app
(`Contents/PlugIns/TouchPassSafari.appex`). With text selected, the context menu has
**Search** → Google (new tab), Google Maps and Yandex Maps (a small window centered over
the current one): the selection comes with the click. Since 1.5 the toolbar button opens a
menu with **Download Video** (below). Passwords and codes never reach the extension.

`activeTab` in the manifest is required: with `contextMenus` alone Safari creates the items
without any error and never shows them. Safari also hides a Developer ID extension that is
not notarized, so a plain `build.sh` build disappears from its list until it is notarized.
The checkbox survives a rebuild of the same extension. Safari refuses to turn the extension
on from a synthetic click ("an app or service interfered with clicking"): a person has to
tick it.

Enable it once: menu «Safari Extension…» → tick TouchPass (Safari 18.4+, because the
extension is Developer ID signed and comes from outside the App Store). It updates with
the app. SwiftPM cannot build an `.appex`, so `build.sh` assembles it by hand and signs
it first, with its own sandbox entitlement. A browser cannot choose where the item sits in
the context menu: Safari decides. Icons are regenerated by `SafariExtension/gen_images.swift`.

### Download Video (since 1.5)

Open a video or a post on YouTube, Instagram, Threads or Facebook, click the TouchPass button
in Safari's toolbar → **Download Video**. The file lands in Downloads as an H.264 mp4 (up to
1080p), a notification says so; the menu shows the progress, Cancel and Show in Finder. A feed
or a profile is not enough: the address must be of one post. From a terminal:
`TouchPass.app/Contents/MacOS/touchpass --download <link> [--to <folder>]`.

How it works: popup (`popup.js`) → `Handler.swift` → a JSON file in the app group folder plus a
distributed notification (`VideoInbox`) → `VideoDownloader.swift` in the app. Which links count
is decided once, in `VideoLink.swift`, compiled into both sides.

- **Threads**: yt-dlp cannot do it. The app reads the post's public page; related posts and
  replies on it have videos too, so only the post with the same code is taken.
- **Instagram**: `page.js` asks the site from the open page, as the signed-in reader, then
  yt-dlp is the fallback. **Facebook, YouTube**: yt-dlp; for Facebook the open page is the fallback.
- **yt-dlp and deno** (YouTube needs a JavaScript engine) come from their GitHub releases on the
  first use (~65 MB, `~/Library/Application Support/TouchPass/video/tools`), checked against the
  published SHA-256; yt-dlp is refreshed weekly and whenever a site stops working.
- **Isolation**: TouchPass holds passwords and has Accessibility, yt-dlp is third-party code.
  It is started "disclaimed" (macOS does not lend it TouchPass's permissions) and in a sandbox
  that cannot read the home folder or the clipboard and writes only to its own work folder.
- **No ffmpeg**: AVFoundation joins the tracks and converts VP9/AV1 to H.264. It reports twice
  the real length for YouTube's fragmented mp4, so the length is taken from the last sample.
- Needs the Developer ID build: an ad-hoc one has no app group, and the menu says so.
- Not possible: an item in the context menu of Safari's address bar. Extensions cannot add one;
  only a macOS Service can, inside its Services submenu.

Not verified as of December 28, 2026: videos visible only to signed-in people (Instagram,
Facebook), and the button inside Safari itself (Safari lets only a person tick the extension on);
the popup, the handler in its sandbox and the app were each tested on this Mac.

## Версия

В файле `VERSION` — формат `MAJOR.MINOR.BUILD`. `MAJOR.MINOR` правишь руками,
`BUILD` **инкрементируется каждой сборкой** (`build.sh`) — то есть каждый билд
получает свой номер: `1.0.7`, `1.0.8`, … Версия подставляется в `Info.plist`
бандла, приложение читает её оттуда: `--version`, первая строка `--status`,
пункт меню, шапка окна. Запуск бинаря из `.build` (мимо бандла) показывает `dev`.

В статус-баре — иконка отпечатка. Меню: «Ввести пароль», «Скопировать пароль», OTP (2FA codes), «Encrypted DNS», «Настройка…», «Safari Extension…», выход.
Один экземпляр (flock): повторный запуск открывает окно в уже работающем.

## Ограничения

- Для локскрина внутри **установленной** сессии Screen Sharing (основной кейс —
  реконнекты). Сам диалог подключения Screen Sharing умеет хранить пароль
  в Keychain и подставлять его сам.
- Пароль должен быть в печатных ASCII: keycode интерпретирует уже удалённая машина
  своей раскладкой, поэтому кириллица и прочее вне ASCII через Screen Sharing не
  дойдут (локально — дойдут, шлём их юникодом; в лог пишется предупреждение).
- Апгрейд безопасности (опционально): signed releases now carry
  `keychain-access-groups`, so the password could move to the data-protection
  keychain with Secure-Enclave binding (`.biometryCurrentSet`) — not done yet;
  the password still uses the LAContext gate described above.
