// The front of the test door: /cklib/ serves the client, /wss passes the websocket to the
// broker unchanged. There is no other route and no data path.
import http from 'node:http';
import net from 'node:net';
import { readFile } from 'node:fs/promises';

const CLIENT = /^\/cklib\/((?:ck|ck-client|ck-store)\.js|package\.json|vendor\/[a-z.]+\.js)$/;

const server = http.createServer(async (req, res) => {
  const file = CLIENT.exec(new URL(req.url, 'http://door').pathname)?.[1];
  const body = file && await readFile(`/cklib/${file}`).catch(() => null);
  if (!body) return res.writeHead(404).end('not found\n');
  res.writeHead(200, {
    'content-type': file.endsWith('.json') ? 'application/json' : 'text/javascript',
    'cache-control': 'no-store',
  }).end(body);
});

server.on('upgrade', (req, socket, head) => {
  if (new URL(req.url, 'http://door').pathname !== '/wss') return socket.end('HTTP/1.1 404 Not Found\r\n\r\n');
  const broker = net.connect(8080, 'nats', () => {
    const headers = Object.entries(req.headers).map(([k, v]) => `${k}: ${v}`).join('\r\n');
    broker.write(`GET / HTTP/1.1\r\n${headers}\r\n\r\n`);
    broker.write(head);
    socket.pipe(broker).pipe(socket);
  });
  const end = () => { socket.destroy(); broker.destroy(); };
  for (const s of [socket, broker]) s.on('error', end).on('close', end);
});

server.listen(8787, () => console.log('test door on http://127.0.0.1:8787'));
