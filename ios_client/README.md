# iPadTollNative v2.0 (Natív iPadOS alkalmazás)

Natív SwiftUI + UIKit iPadOS kliens közvetlen **`UIHoverGestureRecognizer`**, **`UITouch` (240 Hz)**, **`NWBrowser` (Bonjour)**, **`NWListener` (USB-C)**, **`AVCaptureSession` (QR-kód)** és **`AVSampleBufferDisplayLayer` (VideoToolbox H.264 / HEVC)** dekóderrel.

## Rendszerkövetelmények
- **iPadOS:** `16.4+` (Apple Pencil Pro **Szorítás / Squeeze** és **Barrel Roll** funkciókhoz **`iPadOS 17.5+`** szükséges).
- **Windows PC host:** Windows 10 (`1809+`) vagy Windows 11 (64-bit, `iPadTollPortable.exe` .NET 8 single-file — külső FFmpeg nem szükséges).
- **Fejlesztői fordítás (Mac, opcionális):** **Xcode 15.4+ / 16** és **XcodeGen**.

## Telepítés Windows-ról (Mac nélkül)
1. Töltsd le az **`iPadTollNative-unsigned.ipa`** fájlt a [GitHub Releases (legfrissebb verzió)](https://github.com/padam01/ipad_toll/releases/latest) oldalról (vagy a GitHub Actions *Artifacts* fülről).
2. Telepítsd fel az iPadre **SideStore** (ajánlott, PC nélkül automatikusan megújítja a 7 napos aláírást), **AltStore** vagy **Sideloadly** használatával.
3. Az iPaden kapcsold be: **Beállítások → Adatvédelem és biztonság → Fejlesztői mód**, valamint hagyd jóvá a tanúsítványt (**Általános → VPN és eszközkezelés**).
4. Indítsd el a Windows PC-n a `start_fast.bat`-ot (vagy `iPadTollPortable.exe`-t). A host a **Windows Rendszertálcán** indul el (győződj meg róla, hogy a Windows Defender Tűzfal engedélyezi a bejövő **TCP `8080`** portot Wi-Fi módhoz).
5. Első indításkor engedélyezd az iPadOS **Helyi hálózat (Local Network)** és **Kamera** (QR-kód olvasó) engedélyeit (utólag a *Beállítások → Adatvédelem és biztonság* menüben kapcsolhatók vissza).
6. **Csatlakozás:**
   - **QR-kód (ajánlott, TLS 1.3):** Koppints a QR-kód olvasóra, és szkenneld be a PC tálcaablakában megjelenő kódot — a kapcsolat TLS 1.3 ujjlenyomat-ellenőrzéssel (`wss://`) indul, és a PC elmentésre kerül 1-koppintásos újracsatlakozáshoz.
   - **Bonjour / Kézi IP:** Válaszd ki a helyi hálózaton automatikusan megjelenő PC-t, és add meg a 6 számjegyű PIN-t.
   - **USB-C (`<1 ms`):** Kábellel csatlakoztatva (ha a PC-n fut az Apple Mobile Device Service) az iPad `8081`-es lokális portján keresztül Wi-Fi nélkül is automatikusan létrejön a kapcsolat (`USB-C` jelvény a HUD-on).

## Főbb alkalmazáson belüli funkciók (v2.0)
- **Alacsony késleltetésű videódekóder (`0x03` H.264 / `0x04` HEVC / `0x02` JPEG):** Hossz-prefixelt AVCC/HVCC csomagolás, **Ultra gyors / Kiegyensúlyozott / Éles szöveg** presetek, `Auto / HEVC / H.264` kodek választó, **30 / 60 / 120 FPS**, **10–50 Mbps**, **PC kurzor mutatása** és valós `capToSendMs + RTT/2 + encode + decode` HUD telemetria.
- **240 Hz bináris toll (`0x10`) & Wacom ergonómia:** Kötegelt 240 Hz mintavétel, **interaktív 3 pontos nyomásgörbe-szerkesztő + élő tesztpad**, dőlés- és forgatás-érzékeny hover gyűrű, **300 ms tenyérvédelem**, **Zen mód** és **Ujj-zár** (Csak Pencil).
- **Kreatív eszközök:** **8 szeletes Radiális (Pie) gyorsmenü** (Pencil Pro Squeeze / dupla koppintás / HUD), **felugró Blender Numpad + beépített QWERTY**, **szabad ExpressKeys makrószerkesztő** (`Alt+Q`, `Ctrl+B` és tetszőleges kombinációk), **több app-profil** (Blender, Krita, Photoshop, ZBrush, CAD) és **egyedi profil készítése**, **Region Crop**, **automatikus iPad képarány kitöltés**, **virtuális iPad kijelző** és beépített magyar diagnosztikai figyelmeztetések (Windows tűzfal, UIPI admin-ablak).
- **Windows UIPI megjegyzés:** Ha a célalkalmazás (pl. Blender) **Rendszergazdaként** fut Windows-on, az `iPadTollPortable.exe` hostot is Rendszergazdaként kell indítani, különben a Windows blokkolja a bevitelt.

## Fejlesztői fordítás Mac-en (opcionális)
1. Telepítsd az **Xcode 15.4+ / 16** és **XcodeGen** eszközöket (`brew install xcodegen`).
2. `cd ios_client && xcodegen generate`
3. Nyisd meg az `iPadTollNative.xcodeproj` projektet Xcode-ban és futtasd (`Cmd+R`).
