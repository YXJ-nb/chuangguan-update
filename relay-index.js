// 闯关 co-op relay (Node version for Altare / any VPS).
// Same protocol as the Cloudflare Worker version. Server only relays;
// the host phone simulates enemies/bosses.
//   connect:  wss://<host>/room/<6-digit code>?name=<nick>&host=1|0
//
// UDP relay (same port, v79): low-latency fallback when P2P hole
// punching fails. The HTTPS domain only proxies TCP, so clients send
// UDP to the node address directly (e.g. sg-sgp06.altare.global:26522).
//   register/keepalive: 'R' + roomCode(6) + '|' + playerId + '|' + tsMs
//   server ack:         'A' + tsMs + '|' + registeredCountInRoom
//   client -> server:   'D' + roomCode(6) + '|' + targetId + '|' + innerFrame
//   server -> client:   'F' + fromId + '|' + innerFrame
const http = require('http');
const dgram = require('dgram');
const { WebSocketServer } = require('ws');

const PORT = process.env.SERVER_PORT || process.env.PORT || 8080;
const MAX_PLAYERS = 4;
const UDP_EXPIRE_MS = parseInt(process.env.UDP_EXPIRE_MS || '15000', 10);
const rooms = new Map(); // code -> Set of clients

const server = http.createServer((req, res) => {
  if (req.url === '/health' || req.url === '/') {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('chuangguan relay ok');
  } else {
    res.writeHead(404);
    res.end('not found');
  }
});

const wss = new WebSocketServer({ server });

wss.on('connection', (ws, req) => {
  const url = new URL(req.url, 'http://localhost');
  const m = url.pathname.match(/^\/room\/(\d{6})$/);
  if (!m) { ws.close(1008, 'bad room'); return; }
  const code = m[1];
  const name = (url.searchParams.get('name') || '玩家').slice(0, 12);
  const wantHost = url.searchParams.get('host') === '1';
  if (!rooms.has(code)) rooms.set(code, new Set());
  const room = rooms.get(code);
  const existing = [...room];

  let err = null;
  if (wantHost && existing.some((p) => p.me.host)) err = '房间码已被占用，换一个试试';
  else if (!wantHost && !existing.some((p) => p.me.host)) err = '房间不存在，检查房间码';
  else if (existing.length >= MAX_PLAYERS) err = '房间已满（最多4人）';
  if (err) {
    ws.send(JSON.stringify({ t: 'err', msg: err }));
    ws.close(1008, err);
    if (room.size === 0) rooms.delete(code);
    return;
  }

  const id = Math.random().toString(36).slice(2, 8);
  let num = 1;
  while (existing.some((p) => p.me.num === num)) num++;
  const me = { id, name, host: wantHost, num };
  ws.me = me;
  room.add(ws);
  const roster = [...existing.map((p) => p.me), me];
  ws.send(JSON.stringify({ t: 'welcome', id, host: wantHost, num, room: code, players: roster }));
  for (const p of existing) {
    try { p.send(JSON.stringify({ t: 'join', player: me })); } catch (e) {}
  }
  console.log(`room ${code}: ${num}号 joined (${room.size} players)`);

  ws.on('message', (raw) => {
    let msg;
    try { msg = JSON.parse(raw.toString()); } catch (e) { return; }
    if (msg.t === 'ping') {
      ws.send(JSON.stringify({ t: 'pong', ts: msg.ts }));
      return;
    }
    if (msg.t === 'snap' && !me.host) return;
    msg.from = me.id;
    const text = JSON.stringify(msg);
    for (const p of room) {
      if (p === ws) continue;
      if (msg.t === 'hit' && !p.me.host) continue;
      if (msg.to && p.me.id !== msg.to) continue;
      try { p.send(text); } catch (e) {}
    }
  });

  const onGone = () => {
    if (!room.has(ws)) return;
    room.delete(ws);
    for (const p of [...room]) {
      try {
        p.send(JSON.stringify(me.host ? { t: 'hostgone' } : { t: 'leave', id: me.id }));
        if (me.host) p.close(1000, 'host left');
      } catch (e) {}
    }
    if (me.host) room.clear();
    if (room.size === 0) rooms.delete(code);
    console.log(`room ${code}: ${num}号 left`);
  };
  ws.on('close', onGone);
  ws.on('error', onGone);
});

/* ---------- UDP relay ---------- */
const udpEndpoints = new Map(); // room|id -> {address, port, last}
const udp = dgram.createSocket('udp4');

function udpKey(room, id) { return room + '|' + id; }
function roomUdpCount(room) {
  let n = 0;
  for (const k of udpEndpoints.keys()) if (k.startsWith(room + '|')) n++;
  return n;
}

udp.on('message', (msg, rinfo) => {
  if (msg.length < 2 || msg.length > 2048) return;
  const kind = String.fromCharCode(msg[0]);
  if (kind === 'R') {
    // 'R' + room(6) + '|' + id + '|' + ts
    const text = msg.toString('utf8');
    const parts = text.slice(1).split('|');
    if (parts.length < 2) return;
    const room = parts[0], id = parts[1], ts = parts[2] || '0';
    if (!/^\d{6}$/.test(room) || !id || id.length > 32) return;
    udpEndpoints.set(udpKey(room, id),
      { address: rinfo.address, port: rinfo.port, last: Date.now() });
    const ack = Buffer.from('A' + ts + '|' + roomUdpCount(room), 'utf8');
    udp.send(ack, rinfo.port, rinfo.address);
    return;
  }
  if (kind === 'D') {
    // 'D' + room(6) + '|' + targetId + '|' + innerFrame(binary)
    const sep1 = msg.indexOf(0x7c, 7); // '|' after room code
    if (sep1 < 0) return;
    const room = msg.toString('utf8', 1, 7);
    const sep2 = msg.indexOf(0x7c, sep1 + 1);
    if (sep2 < 0) return;
    const targetId = msg.toString('utf8', sep1 + 1, sep2);
    // sender must be registered from this exact endpoint
    let fromId = null;
    for (const [k, ep] of udpEndpoints) {
      if (k.startsWith(room + '|') && ep.address === rinfo.address
          && ep.port === rinfo.port) {
        fromId = k.slice(room.length + 1);
        ep.last = Date.now();
        break;
      }
    }
    if (!fromId || fromId === targetId) return;
    const target = udpEndpoints.get(udpKey(room, targetId));
    if (!target) return;
    const inner = msg.subarray(sep2 + 1);
    const out = Buffer.concat([Buffer.from('F' + fromId + '|', 'utf8'), inner]);
    udp.send(out, target.port, target.address);
  }
});
udp.on('error', (e) => console.log('udp relay error: ' + e.message));

// expire stale UDP registrations
setInterval(() => {
  const now = Date.now();
  for (const [k, ep] of udpEndpoints) {
    if (now - ep.last > UDP_EXPIRE_MS) udpEndpoints.delete(k);
  }
}, 5000).unref();

server.listen(PORT, '0.0.0.0', () => {
  console.log('chuangguan relay listening on port ' + PORT);
});
udp.bind(PORT, '0.0.0.0', () => {
  console.log('chuangguan udp relay listening on port ' + PORT);
});
