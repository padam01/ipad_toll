# iPad Toll — Wacom / Astropad Studio Mód (Natív C# Host + Natív iPadOS)

Alacsony késleltetésű vezeték nélküli képernyő- és **Apple Pencil (Hover + 240 Hz Nyomás + Dőlés + ExpressKeys)** vezérlés Windows PC-hez (pl. Blenderhez).

## Struktúra
- `host/iPadTollHost.cs` / `iPadTollHost.exe` — Natív x64 C# szerver (HTTP + WebSocket + közvetlen Win32 `InjectSyntheticPointerInput` & `SendInput`).
- `start_fast.bat` — Gyors indító (szükség esetén újrafordítja és elindítja `iPadTollHost.exe`-t).
- `public/sender.html` — PC-s WebRTC küldő (Chrome/Edge `getDisplayMedia` + NVENC H.264).
- `public/ipad.html` — WebRTC videó megjelenítő (`?videoOnly=1` a natív iPad appba ágyazva).
- `ios_client/` — Natív iPadOS (SwiftUI + `UIHoverGestureRecognizer` + ExpressKeys) forráskód és XcodeGen konfig.
- `.github/workflows/build-ios.yml` — Automatikus GitHub Actions `.ipa` fordító.

## Használat
1. Indítsd el a Windows PC-n a `start_fast.bat` fájlt (vagy `.\iPadTollHost.exe`).
2. **PC-n (Chrome vagy Edge):** Nyisd meg a `http://localhost:8080/sender` címet, és indítsd el a képernyőmegosztást.
3. **iPaden:** Nyisd meg a telepített **iPad Toll** natív appot, add meg a PC LAN IP címét, és válaszd a **Csatlakozás** gombot.
4. **Blender:** `Edit > Preferences > Input > Tablet > Tablet API` → **Windows Ink**.
