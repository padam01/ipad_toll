const http = require('http');
const https = require('https');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const os = require('os');
const { spawn, execFileSync } = require('child_process');

const USE_HTTPS = process.env.HTTPS === '1';
const PORT = Number(process.env.PORT || (USE_HTTPS ? 8443 : 8080));
const CERT_DIR = path.join(__dirname, 'certs');
const PFX_PATH = path.join(CERT_DIR, 'server.pfx');
const PFX_PASS = 'ipad-toll-local';
const PUBLIC_DIR = path.join(__dirname, 'public');

function getLanIps() {
  const nets = os.networkInterfaces();
  const ips = [];
  for (const name of Object.keys(nets)) {
    for (const net of nets[name] || []) {
      if (net.family === 'IPv4' && !net.internal) {
        ips.push(net.address);
      }
    }
  }
  return ips;
}

function ensureCertPfx() {
  if (fs.existsSync(PFX_PATH)) return;
  fs.mkdirSync(CERT_DIR, { recursive: true });
  const dnsNames = ['localhost', ...getLanIps()];
  const dnsList = dnsNames.map((d) => `'${d}'`).join(',');
  const psScript = [
    `$ErrorActionPreference = 'Stop'`,
    `$pwd = ConvertTo-SecureString -String '${PFX_PASS}' -Force -AsPlainText`,
    `$cert = New-SelfSignedCertificate -DnsName @(${dnsList}) -CertStoreLocation 'Cert:\\CurrentUser\\My' -FriendlyName 'iPadTollBridge' -NotAfter (Get-Date).AddYears(2)`,
    `Export-PfxCertificate -Cert $cert -FilePath '${PFX_PATH.replace(/'/g, "''")}' -Password $pwd | Out-Null`,
    `Remove-Item -Path ("Cert:\\CurrentUser\\My\\" + $cert.Thumbprint) -Force`
  ].join('; ');

  console.log('[TLS] Generating local self-signed PFX certificate...');
  execFileSync('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', psScript], {
    stdio: 'inherit'
  });
}

// --- Minimal RFC 6455 WebSocket Server (zero external deps) ---
function createWsServer(httpServer, onClient) {
  httpServer.on('upgrade', (req, socket) => {
    const key = req.headers['sec-websocket-key'];
    if (!key) {
      socket.destroy();
      return;
    }
    const accept = crypto
      .createHash('sha1')
      .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
      .digest('base64');

    socket.write(
      [
        'HTTP/1.1 101 Switching Protocols',
        'Upgrade: websocket',
        'Connection: Upgrade',
        `Sec-WebSocket-Accept: ${accept}`,
        '\r\n'
      ].join('\r\n')
    );

    const client = {
      socket,
      role: null,
      send(obj) {
        const payload = Buffer.from(typeof obj === 'string' ? obj : JSON.stringify(obj), 'utf8');
        const len = payload.length;
        let header;
        if (len < 126) {
          header = Buffer.alloc(2);
          header[0] = 0x81;
          header[1] = len;
        } else if (len < 65536) {
          header = Buffer.alloc(4);
          header[0] = 0x81;
          header[1] = 126;
          header.writeUInt16BE(len, 2);
        } else {
          header = Buffer.alloc(10);
          header[0] = 0x81;
          header[1] = 127;
          header.writeBigUInt64BE(BigInt(len), 2);
        }
        if (!socket.destroyed) socket.write(Buffer.concat([header, payload]));
      }
    };

    let buffer = Buffer.alloc(0);
    let fragments = [];

    socket.on('data', (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length >= 2) {
        const b0 = buffer[0];
        const b1 = buffer[1];
        const fin = (b0 & 0x80) !== 0;
        const opcode = b0 & 0x0f;
        const masked = (b1 & 0x80) !== 0;
        let payloadLen = b1 & 0x7f;
        let offset = 2;

        if (payloadLen === 126) {
          if (buffer.length < 4) return;
          payloadLen = buffer.readUInt16BE(2);
          offset = 4;
        } else if (payloadLen === 127) {
          if (buffer.length < 10) return;
          payloadLen = Number(buffer.readBigUInt64BE(2));
          offset = 10;
        }

        const maskLen = masked ? 4 : 0;
        if (buffer.length < offset + maskLen + payloadLen) return;

        let payload = buffer.subarray(offset + maskLen, offset + maskLen + payloadLen);
        if (masked) {
          const mask = buffer.subarray(offset, offset + 4);
          const unmasked = Buffer.allocUnsafe(payloadLen);
          for (let i = 0; i < payloadLen; i++) {
            unmasked[i] = payload[i] ^ mask[i & 3];
          }
          payload = unmasked;
        }
        buffer = buffer.subarray(offset + maskLen + payloadLen);

        if (opcode === 0x8) {
          socket.end();
          return;
        }
        if (opcode === 0x9) {
          // Ping -> Pong
          const pong = Buffer.concat([Buffer.from([0x8a, payload.length]), payload]);
          if (!socket.destroyed) socket.write(pong);
          continue;
        }
        if (opcode === 0x1 || opcode === 0x0) {
          fragments.push(payload);
          if (fin) {
            const full = Buffer.concat(fragments).toString('utf8');
            fragments = [];
            if (client.onmessage) client.onmessage(full);
          }
        }
      }
    });

    socket.on('close', () => {
      if (client.onclose) client.onclose();
    });
    socket.on('error', () => {
      if (client.onclose) client.onclose();
    });

    onClient(client);
  });
}

// --- Windows Ink Pen Injector Process ---
let penProc = null;
let monitors = [];

function startPenInjector() {
  const scriptPath = path.join(__dirname, 'pen_injector.ps1');
  penProc = spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptPath], {
    stdio: ['pipe', 'pipe', 'pipe']
  });

  let outBuf = '';
  penProc.stdout.on('data', (d) => {
    outBuf += d.toString('utf8');
    let idx;
    while ((idx = outBuf.indexOf('\n')) !== -1) {
      const line = outBuf.slice(0, idx).trim();
      outBuf = outBuf.slice(idx + 1);
      if (line.startsWith('READY:') || line.startsWith('MONITORS:')) {
        const raw = line.split(':').slice(1).join(':');
        monitors = raw ? raw.split(';') : [];
        console.log('[PenInjector] Monitors:', monitors);
        broadcast({ type: 'monitors', monitors });
      }
    }
  });

  penProc.stderr.on('data', (d) => {
    console.error('[PenInjector stderr]', d.toString('utf8').trim());
  });

  penProc.on('exit', (code) => {
    console.error(`[PenInjector] Exited with code ${code}`);
    penProc = null;
  });
}

const clients = new Set();

function broadcast(msg, filterFn) {
  for (const c of clients) {
    if (!filterFn || filterFn(c)) {
      c.send(msg);
    }
  }
}

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.css': 'text/css; charset=utf-8'
};

if (USE_HTTPS) {
  ensureCertPfx();
}
startPenInjector();

const requestHandler = (req, res) => {
  const urlPath = (req.url || '/').split('?')[0];
  let filePath = null;
  if (urlPath === '/' || urlPath === '/ipad') {
    filePath = path.join(PUBLIC_DIR, 'ipad.html');
  } else if (urlPath === '/sender') {
    filePath = path.join(PUBLIC_DIR, 'sender.html');
  } else {
    const candidate = path.normalize(path.join(PUBLIC_DIR, urlPath));
    if (candidate.startsWith(PUBLIC_DIR) && fs.existsSync(candidate) && fs.statSync(candidate).isFile()) {
      filePath = candidate;
    }
  }

  if (!filePath) {
    res.writeHead(404);
    res.end('Not found');
    return;
  }

  const ext = path.extname(filePath);
  res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream' });
  fs.createReadStream(filePath).pipe(res);
};

const server = USE_HTTPS
  ? https.createServer({ pfx: fs.readFileSync(PFX_PATH), passphrase: PFX_PASS }, requestHandler)
  : http.createServer(requestHandler);

let penPacketCount = 0;

createWsServer(server, (client) => {
  clients.add(client);

  client.onmessage = (raw) => {
    // Fast-path: compact CSV pen ("p,..."), keyboard ("k,..."), or mouse ("m,...") packet
    if (raw.startsWith('p,') || raw.startsWith('k,') || raw.startsWith('m,')) {
      if (raw.startsWith('p,')) {
        penPacketCount++;
        if (penPacketCount === 1 || penPacketCount % 200 === 0) {
          console.log(`[Pen] #${penPacketCount} -> ${raw.slice(2)}`);
        }
      }
      if (penProc && penProc.stdin.writable) {
        penProc.stdin.write(raw + '\n');
      }
      return;
    }

    let msg;
    try {
      msg = JSON.parse(raw);
    } catch {
      return;
    }

    if (msg.type === 'register') {
      client.role = msg.role; // 'sender' | 'ipad'
      client.send({ type: 'monitors', monitors });
      console.log(`[WS] Registered ${client.role}`);
      // Notify peers
      broadcast({ type: 'peer-ready', role: client.role }, (c) => c !== client);
    } else if (msg.type === 'refresh-monitors') {
      if (penProc && penProc.stdin.writable) {
        penProc.stdin.write('REFRESH_MONITORS\n');
      }
    } else if (msg.type === 'offer' || msg.type === 'answer' || msg.type === 'ice') {
      // Relay WebRTC signaling to the opposite role
      const targetRole = client.role === 'sender' ? 'ipad' : 'sender';
      broadcast(msg, (c) => c !== client && c.role === targetRole);
    }
  };

  client.onclose = () => {
    clients.delete(client);
  };
});

server.listen(PORT, '0.0.0.0', () => {
  const ips = getLanIps();
  const proto = USE_HTTPS ? 'https' : 'http';
  console.log('\n==================================================');
  console.log(` iPad Toll Bridge (${proto.toUpperCase()} + WebRTC + Windows Ink)`);
  console.log('==================================================');
  console.log(` 1) PC (Chrome/Edge): ${proto}://localhost:${PORT}/sender`);
  for (const ip of ips) {
    console.log(` 2) iPad (Safari):    ${proto}://${ip}:${PORT}/`);
  }
  console.log('==================================================\n');
});
