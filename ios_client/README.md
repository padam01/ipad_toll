# iPadTollNative (Natív iPadOS alkalmazás)

Ez a natív SwiftUI + UIKit iPadOS kliens közvetlenül az Apple **`UIHoverGestureRecognizer`** és **`UITouch` (240 Hz, `preciseLocation`, `force`, `altitudeAngle`, `azimuthAngle`)** API-ját használja, így **nincs Safari WebKit korlát** – a Hover, Nyomás és Dőlés garantáltan működik.

## Fordítás és telepítés iPadre (Mac + Xcode szükséges)
1. Nyiss **Xcode**-ot Mac-en → **Create New Project** → **iOS** → **App** (Interface: `SwiftUI`, Language: `Swift`, Név: `iPadTollNative`, Minimum Deployments: `iPadOS 16.4+`).
2. Másold be a projektbe az `ios_client/iPadTollNative/` mappa fájljait:
   - `iPadTollNativeApp.swift`
   - `ContentView.swift`
   - `PencilOverlayView.swift`
   - `Info.plist` (vagy add hozzá a Target `Info` fülén az `App Transport Security Settings -> Allow Arbitrary Loads = YES` és `Allow Local Networking = YES` kulcsokat).
3. Csatlakoztasd az iPadet USB-n, válaszd ki célként (*Signing & Capabilities* alatt saját ingyenes Apple ID-val is aláírható), és nyomj **Run (Cmd+R)**-t.
4. A Windows PC-n futtasd `npm start`-ot és a `http://localhost:8080/sender` oldalon indítsd el a képernyőmegosztást, majd az iPad appban add meg a PC LAN IP címét!
