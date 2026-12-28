/**
 * GARAGE secure ImageKit upload proxy.
 * IMAGEKIT_PRIVATE_KEY must remain a Cloudflare Secret.
 */
const corsHeaders = () => ({
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "Authorization, Content-Type",
  "Access-Control-Max-Age": "86400",
});

export default {
  async fetch(request, env) {
    const headers = corsHeaders();
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (request.method !== "POST") return Response.json({ error: "Method not allowed" }, { status: 405, headers });
    const missingConfig = [];
    if (!env.IMAGEKIT_PRIVATE_KEY) missingConfig.push("IMAGEKIT_PRIVATE_KEY");
    if (!env.FIREBASE_WEB_API_KEY) missingConfig.push("FIREBASE_WEB_API_KEY");
    if (missingConfig.length) {
      return Response.json({ error: "Worker configuration is incomplete", missing: missingConfig }, { status: 500, headers });
    }
    const authorization = request.headers.get("Authorization") || "";
    const match = authorization.match(/^Bearer\s+(.+)$/i);
    if (!match) return Response.json({ error: "Sign-in required" }, { status: 401, headers });
    const verifyResponse = await fetch(
      `https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${encodeURIComponent(env.FIREBASE_WEB_API_KEY)}`,
      { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ idToken: match[1] }) },
    );
    if (!verifyResponse.ok) {
      let firebaseError = "Firebase token verification failed";
      try {
        const verificationBody = await verifyResponse.json();
        firebaseError = verificationBody?.error?.message || firebaseError;
      } catch (_) {}
      return Response.json({ error: "Firebase token verification failed", code: firebaseError }, { status: 401, headers });
    }
    let incoming;
    try { incoming = await request.formData(); }
    catch (_) { return Response.json({ error: "Invalid upload form" }, { status: 400, headers }); }
    const file = incoming.get("file");
    const fileName = String(incoming.get("fileName") || "garage-upload.jpg");
    const folder = String(incoming.get("folder") || "/garage/uploads");
    if (!(file instanceof File)) return Response.json({ error: "Upload file is missing" }, { status: 400, headers });
    if (!folder.startsWith("/garage/") || folder.includes("..")) return Response.json({ error: "Invalid upload folder" }, { status: 400, headers });
    const uploadForm = new FormData();
    uploadForm.set("file", file, fileName);
    uploadForm.set("fileName", fileName);
    uploadForm.set("folder", folder);
    uploadForm.set("useUniqueFileName", "true");
    const imageKitAuth = btoa(env.IMAGEKIT_PRIVATE_KEY + ":");
    const uploadResponse = await fetch("https://upload.imagekit.io/api/v1/files/upload", {
      method: "POST", headers: { Authorization: "Basic " + imageKitAuth }, body: uploadForm,
    });
    const responseBody = await uploadResponse.text();
    return new Response(responseBody, {
      status: uploadResponse.status,
      headers: { ...headers, "Content-Type": uploadResponse.headers.get("Content-Type") || "application/json", "Cache-Control": "no-store" },
    });
  },
};
