/**
 * GARAGE ImageKit upload-auth Worker.
 * Deploy as a Cloudflare Worker. Add IMAGEKIT_PRIVATE_KEY as a Secret.
 * Set GARAGE_ORIGIN to the exact deployed GARAGE web origin.
 */
const corsHeaders = (origin, allowedOrigin) => ({
  "Access-Control-Allow-Origin": origin === allowedOrigin ? origin : allowedOrigin,
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "Authorization, Content-Type",
  "Vary": "Origin",
});

export default {
  async fetch(request, env) {
    const origin = request.headers.get("Origin") || "";
    const allowedOrigin = env.GARAGE_ORIGIN || "";
    const headers = corsHeaders(origin, allowedOrigin);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers });
    }
    if (request.method !== "GET") {
      return Response.json({ error: "Method not allowed" }, { status: 405, headers });
    }
    if (!env.IMAGEKIT_PRIVATE_KEY || !env.IMAGEKIT_PUBLIC_KEY || !env.FIREBASE_WEB_API_KEY) {
      return Response.json({ error: "Worker secrets/configuration are incomplete" }, { status: 500, headers });
    }
    if (!allowedOrigin || (origin && origin !== allowedOrigin)) {
      return Response.json({ error: "Origin not allowed" }, { status: 403, headers });
    }

    const authorization = request.headers.get("Authorization") || "";
    const match = authorization.match(/^Bearer\s+(.+)$/i);
    if (!match) {
      return Response.json({ error: "Sign-in required" }, { status: 401, headers });
    }

    // Validate the Firebase ID token with Firebase Authentication before signing uploads.
    const verifyResponse = await fetch(
      `https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${encodeURIComponent(env.FIREBASE_WEB_API_KEY)}`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ idToken: match[1] }),
      },
    );
    if (!verifyResponse.ok) {
      return Response.json({ error: "Invalid or expired sign-in" }, { status: 401, headers });
    }

    const token = crypto.randomUUID();
    const expire = Math.floor(Date.now() / 1000) + 10 * 60;
    const encoder = new TextEncoder();
    const key = await crypto.subtle.importKey(
      "raw",
      encoder.encode(env.IMAGEKIT_PRIVATE_KEY),
      { name: "HMAC", hash: "SHA-1" },
      false,
      ["sign"],
    );
    const signatureBytes = await crypto.subtle.sign(
      "HMAC",
      key,
      encoder.encode(token + expire),
    );
    const signature = Array.from(new Uint8Array(signatureBytes))
      .map((byte) => byte.toString(16).padStart(2, "0"))
      .join("");

    return Response.json(
      { token, expire, signature, publicKey: env.IMAGEKIT_PUBLIC_KEY },
      { status: 200, headers: { ...headers, "Cache-Control": "no-store" } },
    );
  },
};
