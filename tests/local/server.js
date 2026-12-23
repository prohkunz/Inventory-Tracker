// Local stand-in for Supabase + GitHub Pages, for tests only.
//   /            the app files            /auth/v1/*  toy sign-in (any password)
//   /rest/v1/*   PostgREST (row limit 1,000, same as Supabase)
// Env: PORT, PGRST (PostgREST address), JWT_SECRET, SUPABASE_JS (path of the library), APP_DIR
const http = require("http"), fs = require("fs"), path = require("path"), crypto = require("crypto");
const { PORT = 8090, PGRST = "http://127.0.0.1:3100", JWT_SECRET, APP_DIR = path.join(__dirname, "../..") } = process.env;
const users = JSON.parse(process.env.USERS || "{}");          // email -> id
const b64 = (o) => Buffer.from(typeof o === "string" ? o : JSON.stringify(o)).toString("base64url");
function jwt(sub, email) {
  const body = b64({ alg: "HS256", typ: "JWT" }) + "." + b64({ sub, email, role: "authenticated", aud: "authenticated", exp: Math.floor(Date.now() / 1000) + 86400 });
  return body + "." + crypto.createHmac("sha256", JWT_SECRET).update(body).digest("base64url");
}
const types = { ".html": "text/html", ".js": "text/javascript", ".json": "application/json", ".png": "image/png" };
http.createServer((req, res) => {
  const url = new URL(req.url, "http://x");
  const cors = { "access-control-allow-origin": "*", "access-control-allow-headers": "*", "access-control-allow-methods": "*", "access-control-expose-headers": "*" };
  if (req.method === "OPTIONS") { res.writeHead(204, cors); return res.end(); }
  const chunks = []; req.on("data", (c) => chunks.push(c)); req.on("end", () => {
    const body = Buffer.concat(chunks);
    if (url.pathname.startsWith("/auth/v1/")) {
      if (url.pathname.endsWith("/logout")) { res.writeHead(204, cors); return res.end(); }
      const email = JSON.parse(body.toString() || "{}").email, id = users[email];
      res.writeHead(id ? 200 : 400, { ...cors, "content-type": "application/json" });
      if (!id) return res.end('{"error_description":"Invalid login credentials"}');
      const user = { id, email, aud: "authenticated", role: "authenticated", app_metadata: {}, user_metadata: {}, created_at: "2026-01-01T00:00:00Z" };
      return res.end(JSON.stringify({ access_token: jwt(id, email), token_type: "bearer", expires_in: 86400, expires_at: Math.floor(Date.now() / 1000) + 86400, refresh_token: "r", user }));
    }
    if (url.pathname.startsWith("/rest/v1/")) {
      const h = { ...req.headers }; delete h.host; delete h["accept-encoding"];
      const p = http.request(PGRST + req.url.slice(8), { method: req.method, headers: h }, (r) => { res.writeHead(r.statusCode, { ...r.headers, ...cors }); r.pipe(res); });
      p.on("error", () => { res.writeHead(502, cors); res.end(); }); return p.end(body);
    }
    if (url.pathname === "/supabase.js") { res.writeHead(200, { "content-type": "text/javascript" }); return res.end(fs.readFileSync(process.env.SUPABASE_JS)); }
    const f = path.join(APP_DIR, url.pathname === "/" ? "index.html" : path.normalize(url.pathname));
    fs.readFile(f, (e, d) => { res.writeHead(e ? 404 : 200, { "content-type": types[path.extname(f)] || "text/plain" }); res.end(e ? "" : d); });
  });
}).listen(PORT, () => console.log("ready"));
