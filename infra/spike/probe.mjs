// Independent probe using the node mqtt package over TLS 443 with ALPN "mqtt".
// Usage: node probe.mjs [--mode=username|default] ; reads .spike-env. Exits 0 on success.
import { readFileSync } from "node:fs";
import mqtt from "mqtt";
const env = Object.fromEntries(readFileSync(new URL("./.spike-env", import.meta.url), "utf8").split("\n").filter(Boolean).map((l) => l.split(/=(.*)/s).slice(0, 2)));
const mode = (process.argv.find((a) => a.startsWith("--mode=")) ?? "--mode=username").slice(7);
const topic = `remote/${env.SPIKE_DEVICE_ID}/probe`;
function connect(password, id) {
  const username = mode === "username" ? `spike?x-amz-customauthorizer-name=${env.SPIKE_AUTHORIZER}` : "spike";
  return mqtt.connect({ protocol: "mqtts", host: env.SPIKE_ENDPOINT, port: 443, ALPNProtocols: ["mqtt"], servername: env.SPIKE_ENDPOINT, username, password, clientId: id, reconnectPeriod: 0, connectTimeout: 10000 });
}
const once = (c, ev) => new Promise((res, rej) => { c.once(ev, res); c.once("error", rej); c.once("close", () => rej(new Error("closed"))); });
const good = connect(env.SPIKE_TOKEN, "probe-good");
await once(good, "connect");
await new Promise((res, rej) => good.subscribe(topic, (e, g) => (e || g?.[0]?.qos === 128 ? rej(e ?? new Error("sub denied")) : res())));
const got = new Promise((res) => good.once("message", (t, m) => res(m.toString())));
good.publish(topic, "hello");
const msg = await Promise.race([got, new Promise((_, r) => setTimeout(() => r(new Error("no message")), 8000))]);
if (msg !== "hello") throw new Error("bad payload");
console.log("good token: connect, subscribe, publish, receive OK");
good.end(true);
const bad = connect("wrong-token", "probe-bad");
let refused = false;
try { await once(bad, "connect"); } catch { refused = true; }
bad.end(true);
if (!refused) throw new Error("bad token was accepted");
console.log("bad token: refused OK");
process.exit(0);
