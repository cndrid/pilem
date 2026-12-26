// Perantara subtitle Pilem (Cloudflare Worker).
//
// Aplikasi Pilem meminta subtitle ke Worker ini; Worker meneruskan
// permintaan ke SubSource API dengan API key pemilik yang tersimpan
// sebagai Secret bernama SUBSOURCE_API_KEY di Cloudflare. Kunci tidak
// pernah ada di aplikasi maupun repo, dan pengguna tidak perlu
// mengisi kunci apa pun.
//
// Hanya tiga jalur GET yang diteruskan:
//   /movies/search?...        cari judul
//   /subtitles?...            daftar subtitle
//   /subtitles/:id/download   unduh arsip subtitle
// Jalur lain ditolak supaya Worker ini tidak bisa dipakai sebagai
// proxy umum oleh orang lain.

const UPSTREAM = "https://api.subsource.net/api/v1";

const ALLOWED = [
  /^\/movies\/search$/,
  /^\/subtitles$/,
  /^\/subtitles\/[^/]+\/download$/,
];

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method !== "GET") {
      return new Response("Method not allowed", { status: 405 });
    }
    if (!ALLOWED.some((pattern) => pattern.test(url.pathname))) {
      return new Response("Not found", { status: 404 });
    }
    if (!env.SUBSOURCE_API_KEY) {
      return new Response("Subtitle service not configured", { status: 503 });
    }

    const upstreamUrl = UPSTREAM + url.pathname + url.search;
    const upstream = await fetch(upstreamUrl, {
      headers: {
        "X-API-Key": env.SUBSOURCE_API_KEY,
        Accept: request.headers.get("Accept") || "application/json",
      },
    });

    const headers = new Headers();
    const contentType = upstream.headers.get("Content-Type");
    if (contentType) headers.set("Content-Type", contentType);
    const disposition = upstream.headers.get("Content-Disposition");
    if (disposition) headers.set("Content-Disposition", disposition);

    return new Response(upstream.body, {
      status: upstream.status,
      headers,
    });
  },
};
