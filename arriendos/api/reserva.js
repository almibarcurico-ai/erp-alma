// Página de reservas por negocio (/reservas/<slug>): sirve reservas/index.html con el <head> del negocio
// (título, descripción, vista previa para WhatsApp/Instagram/Facebook, íconos y datos para Google) y con
// los datos de web_cabanas ya incluidos, para que la página se dibuje sin esperar otra consulta.
// Si algo falla, entrega la página tal cual: ella misma carga los datos en el navegador.
const fs = require("fs");
const path = require("path");

const SUPABASE_URL = "https://xieoddpllbxtwqmhgkui.supabase.co";
const SUPABASE_KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InhpZW9kZHBsbGJ4dHdxbWhna3VpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTI1MzMzNDYsImV4cCI6MjEwODEwOTM0Nn0.odxeZncpiyRthgHVRvXLkDISzbjAT21_G1S_OIOa5XU";

let plantilla = null;
const leerPlantilla = () => plantilla || (plantilla = fs.readFileSync(path.join(__dirname, "..", "reservas", "index.html"), "utf8"));

const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
// JSON dentro de <script>: sin "<" para que nadie pueda cerrar la etiqueta desde los datos
const jsonSeguro = v => JSON.stringify(v).replace(/</g, "\\u003c").replace(/\u2028/g, "\\u2028").replace(/\u2029/g, "\\u2029");
const recortar = (t, n) => { t = String(t || "").replace(/\s+/g, " ").trim(); return t.length > n ? t.slice(0, n - 1).trimEnd() + "…" : t; };

async function datosDe(slug) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 2500);
  try {
    const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/web_cabanas`, {
      method: "POST", signal: ctrl.signal,
      headers: { apikey: SUPABASE_KEY, Authorization: `Bearer ${SUPABASE_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ p_slug: slug }),
    });
    return r.ok ? await r.json() : null;
  } finally { clearTimeout(t); }
}

function armar(html, d, slug, origen) {
  const E = d.empresa || {}, cabanas = d.cabanas || [];
  const abs = u => !u ? "" : /^https:\/\//.test(u) ? u : /^\//.test(u) ? origen + u : "";
  const url = `${origen}/reservas/${slug}`;
  const c0 = cabanas.find(c => c.lat != null && c.lng != null) || {};
  const lugar = [c0.comuna, c0.ciudad].filter((v, i, a) => v && a.indexOf(v) === i).join(", ");
  const titulo = `${E.titulo || E.nombre}${lugar ? ` · ${c0.comuna || lugar}` : ""}`;
  const desc = recortar(E.descripcion || `Cabañas en ${lugar || "Chile"}. Mira fotos, disponibilidad y reserva en línea.`, 180);
  const imagen = abs(E.og) || abs(E.portada) || abs(((cabanas[0] || {}).fotos || [])[0]);
  const icono = abs(E.icono) || abs(E.logo), icono180 = abs(E.icono180) || icono;
  const portada = abs(E.portada);
  const wa = String(E.whatsapp || "").replace(/\D/g, "");
  const ld = {
    "@context": "https://schema.org", "@type": "LodgingBusiness",
    name: E.titulo || E.nombre, description: desc, url,
    ...(imagen ? { image: [imagen] } : {}), ...(abs(E.logo) ? { logo: abs(E.logo) } : {}),
    ...(wa.length >= 8 ? { telephone: "+" + (wa.length === 9 ? "56" + wa : wa) } : {}),
    ...(c0.comuna ? { address: { "@type": "PostalAddress", addressLocality: c0.comuna, addressCountry: "CL" } } : {}),
    ...(c0.lat != null ? { geo: { "@type": "GeoCoordinates", latitude: Number(c0.lat), longitude: Number(c0.lng) } } : {}),
    ...(E.checkIn ? { checkinTime: E.checkIn } : {}), ...(E.checkOut ? { checkoutTime: E.checkOut } : {}),
    ...(E.instagram ? { sameAs: [`https://instagram.com/${String(E.instagram).replace(/^@/, "")}`] } : {}),
  };
  const head = [
    `<title>${esc(titulo)}</title>`,
    `<meta name="description" content="${esc(desc)}"/>`,
    `<link rel="canonical" href="${esc(url)}"/>`,
    `<meta property="og:type" content="website"/>`,
    `<meta property="og:locale" content="es_CL"/>`,
    `<meta property="og:site_name" content="${esc(E.titulo || E.nombre)}"/>`,
    `<meta property="og:title" content="${esc(titulo)}"/>`,
    `<meta property="og:description" content="${esc(desc)}"/>`,
    `<meta property="og:url" content="${esc(url)}"/>`,
    imagen && `<meta property="og:image" content="${esc(imagen)}"/>`,
    imagen && E.og && `<meta property="og:image:width" content="1200"/><meta property="og:image:height" content="630"/>`,
    imagen && `<meta property="og:image:alt" content="${esc(E.titulo || E.nombre)}"/>`,
    `<meta name="twitter:card" content="${imagen ? "summary_large_image" : "summary"}"/>`,
    icono && `<link rel="icon" href="${esc(icono)}"/>`,
    icono180 && `<link rel="apple-touch-icon" href="${esc(icono180)}"/>`,
    /^#[0-9a-f]{6}$/i.test(E.color || "") && `<meta name="theme-color" content="${E.color}"/>`,
    portada && `<link rel="preload" as="image" href="${esc(portada)}" fetchpriority="high"/>`,
    `<script type="application/ld+json">${jsonSeguro(ld)}</script>`,
    `<script>window.__DATOS__=${jsonSeguro(d)};</script>`,
  ].filter(Boolean).join("\n  ");
  return html
    .replace(/<title>[^<]*<\/title>\s*/, "")
    .replace(/<meta name="description"[^>]*>\s*/, "")
    .replace(/<meta name="theme-color"[^>]*>\s*/, m => /^#[0-9a-f]{6}$/i.test(E.color || "") ? "" : m)
    .replace(/<link rel="icon" href="[^"]*"\/>\s*/, m => icono ? "" : m)
    .replace("</head>", `  ${head}\n</head>`)
    .replace('<h1 class="serif" id="titulo">Cargando…</h1>', `<h1 class="serif" id="titulo">${esc(E.titulo || E.nombre)}</h1>`)
    .replace('<p id="descripcion"></p>', `<p id="descripcion">${esc(E.descripcion || "")}</p>`);
}

module.exports = async (req, res) => {
  const slug = String((req.query && req.query.slug) || "").toLowerCase().replace(/[^a-z0-9-]/g, "").slice(0, 40);
  let html = leerPlantilla();
  try {
    if (slug) {
      const d = await datosDe(slug);
      const host = String(req.headers["x-forwarded-host"] || req.headers.host || "").replace(/[^a-z0-9.:-]/gi, "");
      if (d && d.empresa) html = armar(html, d, slug, `https://${host}`);
    }
  } catch (e) { /* sin datos: la página los carga en el navegador */ }
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "public, max-age=0, s-maxage=300, stale-while-revalidate=3600");
  res.statusCode = 200;
  res.end(html);
};
module.exports.armar = armar;
