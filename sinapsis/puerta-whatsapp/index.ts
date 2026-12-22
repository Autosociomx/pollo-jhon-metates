// Sinapsis · Puerta WhatsApp de Conecta X (Pollo Jhon, Fase 1)
// Recibe el mensaje del dueño y crea una SOLICITUD. Nunca publica: publicar exige
// abrir la vista previa y escribir el NIP. Sin los secretos configurados, no atiende.
import { interpretaCambios } from "./interpreta.js";

const env = (k: string) => Deno.env.get(k) ?? "";
const PANEL = "https://autosociomx.github.io/pollo-jhon-metates/panel/";
const NECESARIOS = ["WA_VERIFY_TOKEN", "WA_APP_SECRET", "WA_TOKEN", "WA_PHONE_ID", "WA_GRAPH_VERSION"];

function iguales(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
async function firmaValida(cuerpo: string, cabecera: string | null) {
  const enc = new TextEncoder();
  const k = await crypto.subtle.importKey("raw", enc.encode(env("WA_APP_SECRET")), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const f = new Uint8Array(await crypto.subtle.sign("HMAC", k, enc.encode(cuerpo)));
  return iguales("sha256=" + [...f].map((x) => x.toString(16).padStart(2, "0")).join(""), cabecera ?? "");
}
async function puerta(tel: string, id: string, cambios: unknown, texto: string) {
  const llave = env("SUPABASE_SERVICE_ROLE_KEY");
  const r = await fetch(env("SUPABASE_URL") + "/rest/v1/rpc/puerta_whatsapp", {
    method: "POST",
    headers: { "content-type": "application/json", apikey: llave, authorization: "Bearer " + llave },
    body: JSON.stringify({ p_telefono: tel, p_mensaje_id: id, p_cambios: cambios, p_texto: texto }),
  });
  if (!r.ok) throw new Error("base " + r.status);
  return await r.json();
}
async function responder(tel: string, body: string) {
  const r = await fetch(`https://graph.facebook.com/${env("WA_GRAPH_VERSION")}/${env("WA_PHONE_ID")}/messages`, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: "Bearer " + env("WA_TOKEN") },
    body: JSON.stringify({ messaging_product: "whatsapp", to: tel, type: "text", text: { body } }),
  });
  if (!r.ok) console.error("respuesta WhatsApp", r.status);
}
// deno-lint-ignore no-explicit-any
async function atender(m: any) {
  const acceso = await puerta(m.from, m.id, null, "");
  if (!acceso.registrado || acceso.repetido) return; // teléfono no registrado: silencio
  if (m.type !== "text") return await responder(m.from, "Por ahora solo leo texto. Escriba su cambio, por ejemplo: clásica a 115.");
  const texto = String(m.text?.body ?? "").slice(0, 500);
  const r = interpretaCambios(texto);
  if (r.pregunta) return await responder(m.from, r.pregunta + "\n\nNo cambié nada.");
  const s = await puerta(m.from, m.id, r.cambios, texto);
  if (s.repetido) return;
  if (!s.ok) return await responder(m.from, s.error + "\n\nNo cambié nada.");
  await responder(m.from, "Así va a quedar su página:\n" + PANEL + "#v=" + s.vista + "\n\nÁbralo, revíselo y publíquelo con su NIP. Todavía no se ha publicado.");
}

Deno.serve(async (req) => {
  if (NECESARIOS.some((k) => !env(k))) return new Response("Puerta WhatsApp sin configurar", { status: 503 });
  const u = new URL(req.url);
  if (req.method === "GET") {
    const ok = u.searchParams.get("hub.mode") === "subscribe" && iguales(u.searchParams.get("hub.verify_token") ?? "", env("WA_VERIFY_TOKEN"));
    return ok ? new Response(u.searchParams.get("hub.challenge") ?? "") : new Response("No", { status: 403 });
  }
  if (req.method !== "POST") return new Response("No", { status: 405 });
  const cuerpo = await req.text();
  if (!(await firmaValida(cuerpo, req.headers.get("x-hub-signature-256")))) return new Response("Firma no válida", { status: 401 });
  try {
    for (const e of JSON.parse(cuerpo).entry ?? [])
      for (const c of e.changes ?? [])
        if (c.value?.metadata?.phone_number_id === env("WA_PHONE_ID"))
          for (const m of c.value.messages ?? []) await atender(m);
  } catch (e) {
    console.error("puerta", (e as Error).message);
    return new Response("Reintentar", { status: 500 });
  }
  return new Response("ok");
});
