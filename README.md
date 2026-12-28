# iPad Toll — Natív Wacom / Astropad Studio Mód (Windows + iPadOS)

Vezeték nélküli, alacsony késleltetésű képernyőtükrözés és **Apple Pencil (Hover + 240 Hz Nyomás + Dőlés + Barrel Roll + ExpressKeys + Orbit/Zoom)** vezérlés Windows PC-hez (pl. Blenderhez), **böngésző nélkül**.

## Főbb funkciók
- **100% Natív PC + iPadOS kapcsolat:** Nem igényel böngészőt (`iPadTollPortable.exe` ↔ natív iPad app), automatikus újracsatlakozással.
- **6 számjegyű PIN párosítás & Bonjour LAN felderítés:** A Windows host indításkor kriptográfiailag véletlenszerű **6 számjegyű PIN kódot** generál (elutasítja a böngészős `Origin` kéréseket, és 5 sikertelen kísérlet után bontja a kapcsolatot), valamint hirdeti magát a helyi hálózaton (`_ipadtoll._tcp.local.`), így az iPad app 1 érintéssel megtalálja a PC-t.
- **Automatikus H.264 videó kaszkád (`ffmpeg`):** `h264_nvenc` (NVIDIA) → `h264_amf` (AMD) → `h264_qsv` (Intel Quick Sync) → `h264_mf` (Windows Media Foundation) → `libx264` (`ultrafast zerolatency`) → beépített `BitBlt+JPEG` (0 letöltéses tartalék, `ffmpeg` nélkül is működik).
- **Alkalmazáson belüli videó beállítások:** Élőben állítható **FPS (30 / 60 / 120 FPS ProMotion)**, **Bitráta (10–50 Mbps)** és **PC kurzor mutatása** kapcsoló, valamint azonnali monitorváltás.
- **Apple Pencil natív bevitel:** Valódi lebegtetés (**Hover**), 240 Hz nyomás, dőlés (`tiltX`/`tiltY`), **Apple Pencil Pro Barrel Roll (twist)**, **Wacom nyomásgörbe csúszka**, valamint **Auto / Be / Ki** nyomásmód.
- **Blender mód-specifikus ExpressKeys (4 oldalra dokkolható, méretezhető 75%–160%):** `Sculpt`, `Object`, `Edit`, `Grease` módok, pillanatnyi `Shift`/`Ctrl`/`Alt` tartás, modális `Méret (F)` és `Erő (Shift+F)` húzás.
- **Ujjmozdulatok & Apple Pencil gombok:**
  - *Blender Nézet módban:* `1 ujj húzás`: **Orbit** (`MMB`) · `2 ujj csípés`: **Zoom** · `3 ujj húzás`: **Pan** (`Shift+MMB`)
  - *Helyi nagyítás (Loupe) módban:* `2 ujj csípés`: helyi vászonnagyítás · `3 ujj húzás`: nagyított vászon eltolása
  - *Mindkét módban:* `2 ujj koppintás`: `Undo` · `3 ujj koppintás`: `Redo`
  - Beállításokban: **Rajzolás ujjal és Pencillel is** kapcsoló, Apple Pencil **Dupla koppintás** & **Pro Szorítás (Squeeze)** testreszabás.
- **Élő telemetria a HUD-on:** Becsült hálózati és feldolgozási késleltetés (`RTT/2 + encode + decode`, ms-ben), aktuális `FPS` és az aktív videó enkóder neve.

## Rendszerkövetelmények
- **Windows PC:** Windows 10 (1809+) vagy Windows 11 (64-bit; a beépített Windows Ink `InjectSyntheticPointerInput` API-hoz 1809+ szükséges, a .NET Framework 4.x alapból telepítve van).
- **iPad:** iPadOS **16.4+** (Apple Pencil Pro **Szorítás / Squeeze** és **Barrel Roll** funkciókhoz **iPadOS 17.5+** szükséges).
- **Fejlesztői fordítás (Mac, opcionális):** **Xcode 15.4+** és **XcodeGen**.

## Gyors indítás
1. Töltsd le a [GitHub Releases (legfrissebb verzió)](https://github.com/padam01/ipad_toll/releases/latest) oldalról az `iPadTollNative-unsigned.ipa`, `iPadTollPortable.exe`, `start_fast.bat` (és opcionálisan a `SHA256SUMS.txt` ellenőrző) fájlokat.
2. **iPad:** Telepítsd az `iPadTollNative-unsigned.ipa`-t **SideStore** / **AltStore** / **Sideloadly** segítségével, és kapcsold be a *Beállítások → Adatvédelem és biztonság → Fejlesztői mód*-ot. Első csatlakozáskor engedélyezd a **Helyi hálózat (Local Network)** hozzáférést.
3. **Windows PC:** Indítsd el a `start_fast.bat`-ot (ha hiányzik az `ffmpeg`, automatikusan telepíti `winget`-tel; forráskódból futtatva újrafordítja, Release csomagban pedig közvetlenül elindítja a mellékelt `iPadTollPortable.exe`-t).
   - Opcionális parancssori kapcsolók (`start_fast.bat` továbbítja őket): `--port=8080`, `--pin=123456`, `--no-pin`.
   - Tiszta kilépés: `Ctrl+C` vagy `Ctrl+Q` (illetve a konzolablak bezárása).
4. **Csatlakozás:** Az iPad alkalmazásban válaszd ki a **Bonjour** listában megjelenő PC-t (vagy írd be a kiírt LAN IP címet és portot), add meg a konzolban látható **6 számjegyű PIN kódot**, majd koppints a **Csatlakozás** gombra.
5. **Blender:** `Edit > Preferences > Input > Tablet > Tablet API` → **`Windows Ink`**.

## Hálózat, Tűzfal és Hibaelhárítás
- **Windows Defender Tűzfal (TCP `8080`):** Ha az iPad nem találja vagy nem éri el a PC-t, engedélyezd a bejövő TCP `8080` portot a Privát hálózaton (rendszergazdai PowerShell-ben):
  ```powershell
  New-NetFirewallRule -DisplayName "iPad Toll Host (TCP 8080)" -Direction Inbound -Protocol TCP -LocalPort 8080 -Profile Private -Action Allow
  ```
  Győződj meg róla, hogy a PC és az iPad ugyanazon a privát Wi-Fi/LAN hálózaton van (AP/kliens izoláció nélkül).
- **Windows UIPI (Rendszergazdai ablakok):** A Windows *User Interface Privilege Isolation (UIPI)* biztonsági korlátozása miatt, ha a Blender (vagy más célprogram) **Rendszergazdaként** fut, a `start_fast.bat` / `iPadTollPortable.exe` programot is **Rendszergazdaként** kell elindítani, különben a Windows blokkolja a toll-, egér- és billentyűzet-injektálást. Normál módban futó Blenderhez normál felhasználói jogosultság ajánlott.
- **iPadOS Helyi hálózat (Local Network) engedély:** Ha első indításkor véletlenül elutasítottad a helyi hálózati hozzáférést, kapcsold vissza itt: *Beállítások → Adatvédelem és biztonság → Helyi hálózat → iPad Toll*.
- **LAN biztonsági megjegyzés:** A 6 számjegyű PIN véd a jogosulatlan csatlakozástól, de a videó- és beviteli adatfolyam helyi `ws://` (titkosítatlan) kapcsolaton utazik. Csak megbízható, privát helyi hálózaton (vagy személyes hotspoton) használd, nyilvános Wi-Fi-n ne.

## Licenc
A projekt az [MIT Licenc](LICENSE) alatt érhető el.
