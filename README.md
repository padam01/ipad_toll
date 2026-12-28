# iPad Toll v2.1.3 — Natív Wacom / Astropad Studio Mód (Windows + iPadOS)

Vezeték nélküli (**TLS 1.3 Wi-Fi**) és vezetékes (**USB-C `<1 ms`**) képernyőtükrözés, valamint **240 Hz-es natív Apple Pencil (Hover + Nyomás + Dőlés + Barrel Roll + Szerkeszthető Pie Menü + ExpressKeys + Numpad)** vezérlés Windows PC-hez (Blender, Krita, Photoshop, ZBrush, CAD), **böngésző és külső FFmpeg nélkül**.

## Főbb funkciók (v2.1.3)
- **Nulla-FFmpeg .NET 8 Single-File Windows Host:** Egyetlen önálló `iPadTollPortable.exe` — beépített **DXGI Desktop Duplication** képernyőrögzítéssel és többszintű videó enkóder-kaszkáddal: **direkt CUDA/NVENC H.264** (`auto`/`h264` módban elsőbbséggel) → **Windows MediaFoundation hardveres MFT** (`H.264` / `HEVC`) → **MediaFoundation szoftveres MFT** → **beépített GDI BitBlt + JPEG (`0x02`)** végső fallback. Nincs külső `ffmpeg.exe` telepítés!
- **Windows Rendszertálca (System Tray) + QR-kód ablak:** Csendben fut a tálcán (nincs fekete konzolablak; `--console` kapcsolóval opcionális konzol log + ASCII QR). Jobb klikk menü:
  - **QR-kód és PIN megjelenítése** (élő IP/port/PIN másolás, USB-C státusz)
  - Élő **Enkóder / FPS / Kliensek / USB-C státuszsor**
  - **Tűzfal ellenőrzése** & **Tűzfal szabály hozzáadása**
  - **iPad virtuális kijelző bekapcsolása** & **iPad virtuális kijelző kikapcsolása**
  - **Mentett eszközök visszavonása** (párosított tokenek törlése)
  - **Indítás a Windows-szal**, **Újraindítás**, **Kilépés**
- **QR-kódos TLS 1.3 párosítás + 1-koppintásos újracsatlakozás:** Automatikusan generált ECDSA P-256 tanúsítvány **SHA-256 ujjlenyomat-rögzítéssel** (`wss://`, TLS 1.3), 6 számjegyű CSPRNG PIN, brute-force elleni védelem, böngészős `Origin` kérések elutasítása (`403`), valamint tartós eszköz-tokenek (egyszeri párosítás után 1 érintéssel csatlakozik PIN nélkül). Bonjour/mDNS (`_ipadtoll._tcp`) LAN felderítés is beépítve.
- **USB-C vezetékes mód (`usbmuxd`, `<1 ms` RTT):** Ha az iPad USB-C (vagy Lightning) kábellel csatlakozik a PC-hez, a host `UsbmuxdBridge`-e az Apple Mobile Device Service (`127.0.0.1:27015`) segítségével közvetlenül az iPad `8081`-es portjára kapcsolódik — Wi-Fi, PIN és TLS overhead nélkül, zöld `USB-C` jelvénnyel a HUD-on.
- **Hossz-prefixelt H.264 (`0x03`) / HEVC (`0x04`) videófolyam:** Közvetlen AVCC/HVCC keretezés (megszünteti a 16.7 ms-os Annex-B késleltetést), adaptív bitráta, minőség presetek (**Ultra gyors** / **Kiegyensúlyozott** / **Éles szöveg**), kodek választó (`Auto` / `HEVC` / `H.264`), **30 / 60 / 120 FPS (ProMotion)**, **10–50 Mbps**, **PC kurzor mutatása** és élő HUD telemetria (egyesített késleltetés `ms`-ban, aktuális `FPS`, aktív enkóder és bitráta `Mbps`).
- **Wacom / Astropad Studio ergonómia:**
  - **240 Hz bináris tollcsomag (`0x10`):** Összes `coalescedTouches` minta egyetlen 24 bájtos/minta bináris keretbe kötegelve (Hover, nyomás, dőlés, Apple Pencil Pro Barrel Roll).
  - **Interaktív 3 pontos nyomásgörbe-szerkesztő + élő tesztpad** az egységesített Beállításokban (`Auto` / `Kikapcsolva (Fix 100%)` módok).
  - **Dőlés- és forgatás-érzékeny hover gyűrű**, **300 ms tenyérvédelem**, **Zen mód** és 1-koppintásos **Ujj-zár** (Csak Pencil).
- **Blender & Kreatív munkafolyamat:**
  - **Szerkeszthető Radiális (Pie) gyorsmenü:** Profilonként testreszabható 8 szeletes kör alakú gyorsmenü (Apple Pencil Pro **Szorításra** vagy **dupla koppintásra**), ahol minden szelet felirata, ikonja, színe, művelete vagy billentyűkombója szerkeszthető a Beállításokon belül.
  - **Felugró Numpad + QWERTY:** Lebegő Blender Numpad (`0-9`, `X/Y/Z`, `G/R/S`, `Tab`, `Esc`, `Num 1/3/7/5/0`) és beépített QWERTY billentyűzet (`Shift`/`Ctrl`/`Alt`/`Win` módosítókkal + opcionális Unicode szövegbevitel `text-input`-tal).
  - **Testreszabható ExpressKeys + több app-profil:** Beépített **Blender** (Sculpt/Object/Edit/Grease), **Krita**, **Photoshop**, **ZBrush** és **CAD** profilok, plusz saját nevű egyedi profilok. Egységesített `NavigationStack` makrószerkesztő tetszőleges kombinációkhoz (pl. `Alt+Q`, `Ctrl+B`), `Tap`/`Hold`/`Modális` móddal, sorrend-átrendezéssel, 4 oldalra dokkolható és 75%–160% méretezhető sávval.
  - **Region Crop („Csak vászon”) mód:** Interaktív kijelölés a monitor egy részére (pl. csak a Blender 3D nézet), pontos videó- és toll-koordináta leképezéssel + 1-koppintásos teljes képernyő visszaállítással.
  - **Teljes PC kijelző & letisztított HUD:** Alapból a teljes Windows képernyő látszik levágás nélkül (a Beállításokban bekapcsolható az iPad képarányra kitöltés), átláthatóbb felső HUD gombokkal és magyar diagnosztikai sávval.

## Rendszerkövetelmények
- **Windows PC:** Windows 10 (**1809+**) vagy Windows 11 (64-bit). Az `iPadTollPortable.exe` önálló (self-contained .NET 8), nem igényel külön .NET runtime-ot vagy FFmpeg-et.
  - *USB-C módhoz:* **Apple Mobile Device Service** szükséges (települ az ingyenes Microsoft Store-os **Apple Devices** vagy az **iTunes** alkalmazással).
  - *Forráskódból fordításhoz (opcionális):* **.NET 8 SDK** (`winget install -e --id Microsoft.DotNet.SDK.8`).
- **iPad:** **iPadOS 16.4+** (Apple Pencil Pro **Szorítás / Squeeze** és **Barrel Roll** funkciókhoz **iPadOS 17.5+** szükséges).
- **Fejlesztői fordítás (Mac, opcionális):** **Xcode 15.4+ / 16** és **XcodeGen**.

## Gyors indítás
1. Töltsd le a [GitHub Releases (legfrissebb verzió)](https://github.com/padam01/ipad_toll/releases/latest) oldalról az `iPadTollNative-unsigned.ipa`, `iPadTollPortable.exe` (és opcionálisan a `SHA256SUMS.txt` ellenőrző) fájlokat.
2. **iPad:** Telepítsd az `iPadTollNative-unsigned.ipa`-t **SideStore** / **AltStore** / **Sideloadly** segítségével, kapcsold be a *Beállítások → Adatvédelem és biztonság → Fejlesztői mód*-ot, és engedélyezd a **Helyi hálózat** és **Kamera** (QR-kód) jogosultságokat.
3. **Windows PC:** Indítsd el az `iPadTollPortable.exe`-t. Ha már fut egy példány, az új indítás tisztán lecseréli. Az alkalmazás a **Windows Rendszertálcán** indul (jobb klikk → *QR-kód és PIN megjelenítése*).
   - Parancssori kapcsolók: `--port=8080` (vagy pozicionális `[port]`, pl. `iPadTollPortable.exe 9090`), `--pin=123456`, `--no-pin`, `--console`, `--no-tls` (utóbbi csak debug célra).
4. **Csatlakozás:**
   - **Wi-Fi (TLS 1.3):** Olvasd be a tálcaablakban megjelenő **QR-kódot** az iPad appal (vagy válaszd ki a **Bonjour** listából és add meg a 6 számjegyű PIN-t). Legközelebb a mentett PC 1 érintéssel, PIN nélkül újracsatlakozik.
   - **USB-C (`<1 ms`):** Dugd össze az iPadet és a PC-t kábellel, nyisd meg az iPad appot, majd a kezdőképernyőn koppints az **USB-C** csatlakozás gombra. PIN és Wi-Fi nem kell.
5. **Blender:** `Edit > Preferences > Input > Tablet > Tablet API` → **`Windows Ink`**.

## Virtuális 2. kijelző
Ha az iPadet nem a fő monitor tükrözésére, hanem **önálló 2. rajzmonitorként** szeretnéd használni:
1. Az iPad HUD-on vagy a Beállításokban kapcsold be a **Virtuális iPad kijelzőt**.
2. Ha a Windows már lát második/virtuális monitort, a host azt állítja iPad felbontásra. Egyébként megnyit egy beépített iPad felbontású vásznat.
3. Húzd a Blender vagy a rajzprogram ablakát a második kijelzőre / vászonra. A tálcamenüből ugyanez be- és kikapcsolható.

Opcionálisan telepítheted a nyílt forráskódú **[VirtualDisplayDriver (VDD)](https://github.com/itsmikethetech/Virtual-Display-Driver)** meghajtót is, ha a Windows saját második asztalt szeretnél.

## Hálózat, Tűzfal és Hibaelhárítás
- **Windows Defender Tűzfal (TCP `8080`):** A host induláskor és az iPad csatlakozásakor élőben ellenőrzi a bejövő TCP `8080` szabályt (Public és Private profilokon is). A tálcamenü **Tűzfal ellenőrzése** / **Tűzfal szabály hozzáadása** pontjaival azonnal diagnosztizálható és javítható. Manuálisan (rendszergazdai PowerShell-ben):
  ```powershell
  New-NetFirewallRule -DisplayName "iPad Toll Host (TCP 8080)" -Direction Inbound -Protocol TCP -LocalPort 8080 -Profile Private -Action Allow
  ```
  Győződj meg róla, hogy a PC és az iPad ugyanazon a privát Wi-Fi/LAN hálózaton van (AP/kliens izoláció nélkül).
- **Windows UIPI (Rendszergazdai ablakok):** A Windows *User Interface Privilege Isolation (UIPI)* korlátozása miatt, ha a Blender (vagy más célprogram) **Rendszergazdaként** fut, az `iPadTollPortable.exe` programot is **Rendszergazdaként** kell elindítani, különben a Windows blokkolja a toll-, egér- és billentyűzet-injektálást (a beépített magyar diagnosztikai sáv is figyelmeztet erre).
- **iPadOS engedélyek:** Ha véletlenül elutasítottad a helyi hálózati vagy kamera hozzáférést, kapcsold vissza: *Beállítások → Adatvédelem és biztonság → Helyi hálózat / Kamera → iPad Toll*.
- **USB-C hibaelhárítás:** Győződj meg róla, hogy az **Apple Devices** vagy **iTunes** telepítve van (fut az *Apple Mobile Device Service* a `services.msc`-ben), és az iPaden elfogadtad a *„Megbízol ebben a számítógépben?”* kérdést.

## Licenc
A projekt az [MIT Licenc](LICENSE) alatt érhető el.
