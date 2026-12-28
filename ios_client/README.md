# iPadTollNative v2.1.4 (Natív iPadOS alkalmazás)

Natív SwiftUI + UIKit iPadOS kliens közvetlen **`UIHoverGestureRecognizer`**, **`UITouch` (240 Hz)**, **`NWBrowser` (Bonjour)**, **`NWListener` (USB-C)**, **`AVCaptureSession` (QR-kód)** és **`AVSampleBufferDisplayLayer` (VideoToolbox H.264 / HEVC)** dekóderrel.

## Rendszerkövetelmények
- **iPadOS:** `16.4+` (Apple Pencil Pro **Szorítás / Squeeze** és **Barrel Roll** funkciókhoz **`iPadOS 17.5+`** szükséges).
- **Windows PC host:** Windows 10 (`1809+`) vagy Windows 11 (64-bit, `iPadTollPortable.exe` .NET 8 single-file — külső FFmpeg nem szükséges).
- **Fejlesztői fordítás (Mac, opcionális):** **Xcode 15.4+ / 16** és **XcodeGen**.

## Telepítés Windows-ról (Mac nélkül)
1. Töltsd le az **`iPadTollNative-unsigned.ipa`** fájlt a [GitHub Releases (legfrissebb verzió)](https://github.com/padam01/ipad_toll/releases/latest) oldalról (vagy a GitHub Actions *Artifacts* fülről).
2. Telepítsd fel az iPadre **SideStore** (ajánlott, PC nélkül automatikusan megújítja a 7 napos aláírást), **AltStore** vagy **Sideloadly** használatával.
3. Az iPaden kapcsold be: **Beállítások → Adatvédelem és biztonság → Fejlesztői mód**, valamint hagyd jóvá a tanúsítványt (**Általános → VPN és eszközkezelés**).
4. Indítsd el a Windows PC-n az `iPadTollPortable.exe`-t. Ha már fut egy példány, az új indítás tisztán lecseréli. A host a **Windows Rendszertálcán** indul el (győződj meg róla, hogy a Windows Defender Tűzfal engedélyezi a bejövő **TCP `8080`** portot Wi-Fi módhoz).
5. Első indításkor engedélyezd az iPadOS **Helyi hálózat (Local Network)** és **Kamera** (QR-kód olvasó) engedélyeit (utólag a *Beállítások → Adatvédelem és biztonság* menüben kapcsolhatók vissza).
6. **Csatlakozás:**
   - **QR-kód (ajánlott, TLS 1.3):** Koppints a QR-kód olvasóra, és szkenneld be a PC tálcaablakában megjelenő kódot — a kapcsolat TLS 1.3 ujjlenyomat-ellenőrzéssel (`wss://`) indul, és a PC elmentésre kerül 1-koppintásos újracsatlakozáshoz.
   - **Bonjour / Kézi IP:** Válaszd ki a helyi hálózaton automatikusan megjelenő PC-t, és add meg a 6 számjegyű PIN-t (ha már mentve van a gép, 1 érintéssel csatlakozik).
   - **USB-C (`<1 ms`):** Kábellel csatlakoztatva (ha a PC-n fut az Apple Mobile Device Service) az iPad `8081`-es portján keresztül a kezdőképernyő **USB-C** kártyájáról közvetlenül beléphetsz, Wi-Fi és PIN nélkül (`USB-C` jelvény a HUD-on).

## Főbb alkalmazáson belüli funkciók (v2.1.4)
- **Alacsony késleltetésű videódekóder (`0x03` H.264 / `0x04` HEVC / `0x02` JPEG):** Hossz-prefixelt AVCC/HVCC csomagolás (host oldalon NVENC H.264 → MediaFoundation HEVC/H.264 MFT → SW MFT → GDI/JPEG kaszkád), **Ultra gyors / Kiegyensúlyozott / Éles szöveg** presetek, `Auto / HEVC / H.264` kodek választó, **30 / 60 / 120 FPS**, **10–50 Mbps**, **PC kurzor mutatása** és letisztított HUD telemetria (egyesített késleltetés `ms` + `FPS` + aktív kódoló + bitráta).
- **240 Hz bináris toll (`0x10`) & Wacom ergonómia:** Kötegelt 240 Hz mintavétel, **interaktív 3 pontos nyomásgörbe-szerkesztő + élő tesztpad** (`Auto` / `Kikapcsolva`), dőlés- és forgatás-érzékeny hover gyűrű, **300 ms tenyérvédelem**, **Zen mód** és **Ujj-zár** (Csak Pencil).
- **Kreatív eszközök & egységesített Beállítások:**
  - **Szerkeszthető 8 szeletes Radiális (Pie) gyorsmenü** (Pencil Pro Squeeze / dupla koppintás): profilonként testreszabható szeletek (felirat, ikon, szín, művelet vagy billentyűkombó) közvetlenül a Beállítások `NavigationStack`-jén belül.
  - **Felugró Blender Numpad + beépített QWERTY** (`Shift`/`Ctrl`/`Alt`/`Win` + opcionális Unicode szövegbevitel).
  - **Testreszabható ExpressKeys + több app-profil** (**Blender** Sculpt/Object/Edit/Grease, **Krita**, **Photoshop**, **ZBrush**, **CAD**, plusz egyedi profilok), élőben mentett sorrend- és makrószerkesztővel.
  - **Region Crop („Csak vászon”)** pontos videótéglalap-leképezéssel, **automatikus iPad képarány kitöltés**, **virtuális iPad kijelző** és beépített magyar diagnosztikai figyelmeztetések (Windows tűzfal, UIPI admin-ablak).
- **Windows UIPI megjegyzés:** Ha a célalkalmazás (pl. Blender) **Rendszergazdaként** fut Windows-on, az `iPadTollPortable.exe` hostot is Rendszergazdaként kell indítani, különben a Windows blokkolja a bevitelt.

## Fejlesztői fordítás Mac-en (opcionális)
1. Telepítsd az **Xcode 15.4+ / 16** és **XcodeGen** eszközöket (`brew install xcodegen`).
2. `cd ios_client && xcodegen generate`
3. Nyisd meg az `iPadTollNative.xcodeproj` projektet Xcode-ban és futtasd (`Cmd+R`).
