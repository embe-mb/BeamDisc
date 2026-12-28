package app.beamdisc.javatest;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import org.json.*;

/** Reads from a BeamDisc server. The only thing it ever sends is the sign-in. */
final class Server {
    final String base, token;

    Server(String base, String token) { this.base = base; this.token = token; }

    static String address(String typed) {
        String s = typed.trim();
        if (!s.contains("://")) s = "http://" + s;
        while (s.endsWith("/")) s = s.substring(0, s.length() - 1);
        return s;
    }

    static String signIn(String base, String name, String password) throws Exception {
        HttpURLConnection c = open(base + "/api/v1/auth/login");
        c.setRequestMethod("POST");
        c.setDoOutput(true);
        c.setRequestProperty("Content-Type", "application/x-www-form-urlencoded; charset=utf-8");
        try (OutputStream o = c.getOutputStream()) {
            o.write(("name=" + URLEncoder.encode(name, "UTF-8") + "&password=" + URLEncoder.encode(password, "UTF-8")).getBytes(StandardCharsets.UTF_8));
        }
        return new JSONObject(answer(c)).getString("token");
    }

    String get(String path) throws Exception {
        HttpURLConnection c = open(base + "/" + path);
        c.setRequestProperty("Authorization", "Bearer " + token);
        return answer(c);
    }

    private static HttpURLConnection open(String url) throws IOException {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setConnectTimeout(15000);
        c.setReadTimeout(30000);
        return c;
    }

    private static String answer(HttpURLConnection c) throws IOException {
        int code = c.getResponseCode();
        InputStream in = code < 400 ? c.getInputStream() : c.getErrorStream();
        String s = in == null ? "" : new String(Paths.all(in), StandardCharsets.UTF_8);
        if (code >= 400) {
            try { s = new JSONObject(s).optString("error", s); } catch (JSONException e) { }
            throw new IOException(code + " " + s);
        }
        return s;
    }

    static final class Disc { String url, label; int java; }

    /** The first UHD and the first other Blu-ray with Java menus. */
    List<Disc> javaDiscs() throws Exception {
        Object all = new JSONTokener(get("api/v1/discs")).nextValue();
        JSONArray list = all instanceof JSONArray ? (JSONArray) all : ((JSONObject) all).getJSONArray("discs");
        Disc uhd = null, bd = null;
        for (int i = 0; i < list.length() && (uhd == null || bd == null); i++) {
            JSONObject d = list.getJSONObject(i);
            if (!"bluray".equals(d.optString("kind")) || d.optBoolean("encrypted")) continue;
            boolean u = d.optBoolean("uhd");
            if ((u ? uhd : bd) != null) continue;
            JSONObject s;
            try { s = new JSONObject(get("api/v1/discs/" + d.getString("id") + "/structure")); } catch (IOException e) { continue; }
            boolean java = "bdj".equals(s.optString("top_menu")) || "bdj".equals(s.optString("first_play"));
            if (!java) continue;
            Disc x = new Disc();
            x.url = base + (d.getString("image").startsWith("/") ? "" : "/") + d.getString("image");
            x.label = (u ? "UHD" : "Blu-ray") + " " + d.getString("id");
            if (u) uhd = x; else bd = x;
        }
        List<Disc> r = new ArrayList<>();
        if (uhd != null) r.add(uhd);
        if (bd != null) r.add(bd);
        return r;
    }
}
