# iPadTollNative (Natív iPadOS alkalmazás)

Natív SwiftUI + UIKit iPadOS kliens közvetlen **`UIHoverGestureRecognizer`**, **`UITouch` (240 Hz)** és **`AVSampleBufferDisplayLayer` (VideoToolbox H.264)** dekóderrel.

## Telepítés Windows-ról (Mac nélkül)
1. Töltsd le az **`iPadTollNative-unsigned.ipa`** fájlt a GitHub **Releases** oldaláról (vagy a GitHub Actions *Artifacts* részből).
2. Telepítsd fel az iPadre **SideStore** (ajánlott, PC nélkül automatikusan megújítja a 7 napot), **AltStore** vagy **Sideloadly** használatával.
3. Az iPaden kapcsold be: **Beállítások → Adatvédelem és biztonság → Fejlesztői mód**, valamint hagyd jóvá a tanúsítványt (**Általános → VPN és eszközkezelés**).
4. A Windows PC-n indítsd el a `start_fast.bat`-ot, az iPad appban add meg a kiírt LAN IP címet, és nyomj **Csatlakozás**-t.

## Fejlesztői fordítás Mac-en (opcionális)
1. `cd ios_client && xcodegen generate`
2. Nyisd meg az `iPadTollNative.xcodeproj` projektet Xcode-ban és futtasd (`Cmd+R`).
