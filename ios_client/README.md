# iPadTollNative (Natív iPadOS alkalmazás)

Natív SwiftUI + UIKit iPadOS kliens közvetlen **`UIHoverGestureRecognizer`**, **`UITouch` (240 Hz)**, **`NWBrowser` (Bonjour)** és **`AVSampleBufferDisplayLayer` (VideoToolbox H.264)** dekóderrel.

## Rendszerkövetelmények
- **iPadOS:** `16.4+` (Apple Pencil Pro **Szorítás / Squeeze** és **Barrel Roll** funkciókhoz **`iPadOS 17.5+`** szükséges).
- **Windows PC host:** Windows 10 (`1809+`) vagy Windows 11 (64-bit).
- **Fejlesztői fordítás (Mac, opcionális):** **Xcode 15.4+** és **XcodeGen**.

## Telepítés Windows-ról (Mac nélkül)
1. Töltsd le az **`iPadTollNative-unsigned.ipa`** fájlt a [GitHub Releases (legfrissebb verzió)](https://github.com/padam01/ipad_toll/releases/latest) oldalról (vagy a GitHub Actions *Artifacts* fülről).
2. Telepítsd fel az iPadre **SideStore** (ajánlott, PC nélkül automatikusan megújítja a 7 napos aláírást), **AltStore** vagy **Sideloadly** használatával.
3. Az iPaden kapcsold be: **Beállítások → Adatvédelem és biztonság → Fejlesztői mód**, valamint hagyd jóvá a tanúsítványt (**Általános → VPN és eszközkezelés**).
4. Indítsd el a Windows PC-n a `start_fast.bat`-ot (győződj meg róla, hogy a Windows Defender Tűzfal engedélyezi a bejövő **TCP `8080`** portot).
5. Első indításkor engedélyezd az iPadOS **Helyi hálózat (Local Network)** engedélykérését (ennek hiányában a Bonjour felderítés és a LAN csatlakozás nem fog működni; utólag a *Beállítások → Adatvédelem és biztonság → Helyi hálózat → iPad Toll* menüben kapcsolható vissza).
6. Válaszd ki a **Bonjour** listában automatikusan megjelenő PC-t (vagy add meg manuálisan a LAN IP-t és portot), írd be a PC konzolon kiírt **6 számjegyű PIN kódot**, és koppints a **Csatlakozás** gombra.

## Főbb alkalmazáson belüli funkciók
- **Videó beállítások:** Állítható **FPS (30 / 60 / 120)**, **Bitráta (10–50 Mbps)**, **PC kurzor mutatása**, valamint élő monitorváltás (H.264 kaszkád: `NVENC → AMF → QSV → MF → libx264 → BitBlt+JPEG`).
- **Telemetria HUD:** Valós idejű `FPS`, aktív enkóder és becsült késleltetés (`RTT/2 + encode + decode`).
- **Apple Pencil & Gesztusok:** Hover, 240 Hz nyomás + nyomásgörbe + dőlés + Pencil Pro Barrel Roll/Squeeze, választható **Blender Nézet** (1 ujj Orbit, 2 ujj Zoom, 3 ujj Pan) vagy **Helyi nagyítás (Loupe)** ujjmozdulatok, valamint `2 / 3 ujj koppintás` (`Undo` / `Redo`).
- **Windows UIPI megjegyzés:** Ha a célalkalmazás (pl. Blender) **Rendszergazdaként** fut Windows-on, az `iPadTollPortable.exe` hostot is Rendszergazdaként kell indítani, különben a Windows blokkolja a bevitelt.

## Fejlesztői fordítás Mac-en (opcionális)
1. Telepítsd az **Xcode 15.4+** és **XcodeGen** eszközöket (`brew install xcodegen`).
2. `cd ios_client && xcodegen generate`
3. Nyisd meg az `iPadTollNative.xcodeproj` projektet Xcode-ban és futtasd (`Cmd+R`).
