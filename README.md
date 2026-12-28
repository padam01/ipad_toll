# iPad Toll — Natív Wacom / Astropad Studio Mód (Windows + iPadOS)

Vezeték nélküli, alacsony késleltetésű képernyőtükrözés és **Apple Pencil (Hover + 240 Hz Nyomás + Dőlés + ExpressKeys + Orbit/Zoom)** vezérlés Windows PC-hez (pl. Blenderhez), **böngésző nélkül**.

## Főbb funkciók
- **100% Natív PC + iPadOS kapcsolat:** Nem igényel böngészőt (`iPadTollPortable.exe` ↔ natív iPad app).
- **Automatikus H.264 videó kaszkád (`ffmpeg`):** `h264_nvenc` → `h264_mf` (MediaFoundation hardver) → `libx264` (`ultrafast zerolatency`) → beépített `BitBlt+JPEG` (0 letöltéses tartalék).
- **Apple Pencil natív bevitel:** Valódi lebegtetés (**Hover**), 240 Hz nyomás, dőlés (`tiltX`/`tiltY`), **Wacom nyomásgörbe csúszka**, valamint **automatikus nyomás-kikapcsolás** (fix 100%) a nem nyomásérzékeny iPadeken/tollakon.
- **Blender mód-specifikus ExpressKeys (görgetésmentes, 4 oldalra dokkolható):** `Sculpt`, `Object`, `Edit`, `Grease` módok, pillanatnyi `Shift`/`Ctrl`/`Alt` tartás, modális `Méret (F)` és `Erő (Shift+F)` húzás.
- **Ujjmozdulatok & Apple Pencil gombok:**
  - `1 ujj húzás`: Blender **Orbit** (`MMB`) · `2 ujj csípés`: **Zoom** · `3 ujj húzás`: **Pan** (`Shift+MMB`)
  - `2 / 3 ujj koppintás`: `Undo` / `Redo`
  - Beállításokban: **Rajzolás ujjal és Pencillel is** kapcsoló, Apple Pencil **Dupla koppintás** & **Pro Szorítás (Squeeze)** testreszabás.
- **Élő telemetria a HUD-on:** Valódi végponttól-végpontig mért késleltetés (`ms`) és `FPS`.

## Gyors indítás
1. Töltsd le a legfrissebb **Release**-ből (`v1.0.0`) az `iPadTollNative-unsigned.ipa`, `iPadTollPortable.exe` és `start_fast.bat` fájlokat.
2. **iPad:** Telepítsd az `iPadTollNative-unsigned.ipa`-t **SideStore** / **AltStore** / **Sideloadly** segítségével, és kapcsold be a *Beállítások → Adatvédelem és biztonság → Fejlesztői mód*-ot.
3. **Windows PC:** Indítsd el a `start_fast.bat`-ot (ha hiányzik az `ffmpeg`, automatikusan telepíti `winget`-tel, majd lefordítja és elindítja `iPadTollPortable.exe`-t; kilépéshez `Q` / `Esc` vagy ablakbezárás).
4. **Blender:** `Edit > Preferences > Input > Tablet > Tablet API` → **`Windows Ink`**.
