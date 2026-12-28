# iPad Toll — 100% Natív Wacom / Astropad Studio Mód (Böngésző nélkül)

Alacsony késleltetésű, teljesen natív képernyő- és **Apple Pencil (Hover + 240 Hz Nyomás + Dőlés + ExpressKeys + Orbit/Zoom)** vezérlés Windows PC-hez (pl. Blenderhez), **böngésző és külső letöltések nélkül**.

## Struktúra
- `iPadTollPortable.exe` / `host/iPadTollHost.cs` — Egyetlen hordozható x64 C# alkalmazás (beépített `BitBlt+JPEG` vagy opcionális `ffmpeg` NVENC stream + közvetlen Win32 `InjectSyntheticPointerInput` & `SendInput`).
- `start_fast.bat` — Indító / újrafordító.
- `ios_client/` — Natív iPadOS alkalmazás (SwiftUI + `UIHoverGestureRecognizer` + `NativeH264View` + ExpressKeys).
- `.github/workflows/build-ios.yml` — Automatikus GitHub Actions `.ipa` fordító.

## Használat
1. Indítsd el a Windows PC-n az **`iPadTollPortable.exe`**-t (vagy `start_fast.bat`).
2. Nyisd meg az iPaden a telepített **iPad Toll** natív appot, írd be a kiírt PC IP címet, és nyomj **Csatlakozás**-t.
3. **Blender:** `Edit > Preferences > Input > Tablet > Tablet API` → **Windows Ink**.
