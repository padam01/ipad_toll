# iPad Toll Bridge (WebRTC + Windows Ink Hover)

Vezeték nélküli, alacsony késleltetésű képernyőtükrözés és **Apple Pencil (Hover + Nyomás + Dőlés)** vezérlés Windows PC-hez (pl. Blenderhez), **böngészőből (PWA)**, Mac/Xcode és külső `npm` csomagok nélkül.

## Fájlok
- `server.js` — Helyi HTTPS + RFC 6455 WebSocket + WebRTC jelző szerver (automatikus self-signed PFX tanúsítvánnyal).
- `pen_injector.ps1` — Natív Windows Ink (`CreateSyntheticPointerDevice(PT_PEN)`) injektor C# Win32 P/Invoke réteggel (`POINTER_FLAG_INRANGE` hover támogatással).
- `public/sender.html` — Windows PC-s küldő (Chrome/Edge `getDisplayMedia` + NVENC hardveres WebRTC kódolás).
- `public/ipad.html` — iPad Safari / PWA kliens (`PointerEvent` hover/pressure/tilt/twist továbbítás).

## Használat
1. Indítsd el a szervert a Windows PC-n:
   ```powershell
   npm start
   ```
   *(Alapértelmezés szerint sima HTTP-n fut a `8080`-as porton; ha mégis HTTPS kell, indítsd `HTTPS=1` környezeti változóval.)*
2. **PC-n (Chrome vagy Edge):** Nyisd meg a `http://localhost:8080/sender` címet, és kattints a **Képernyő megosztása** gombra (válaszd ki a megosztandó monitort vagy a Blender ablakot).
3. **iPaden (Safari):** Nyisd meg a konzolban kiírt `http://<PC-IP>:8080/` címet. Opcionálisan: *Megosztás → Főképernyőhöz adás* (teljes képernyős PWA).
4. **Blender beállítás:** `Edit > Preferences > Input > Tablet > Tablet API` → **Windows Ink**.
5. **Tűzfal:** Ha az iPad nem éri el a `8080`-as portot, engedélyezd a bejövő TCP `8080` portot a Windows tűzfalon (Private hálózaton).
