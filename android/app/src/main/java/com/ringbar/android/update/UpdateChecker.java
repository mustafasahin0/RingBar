package com.ringbar.android.update;

import java.net.HttpURLConnection;
import java.net.URL;
import java.util.Locale;

/**
 * Pure Java zero-dependency GitHub Releases update checker (HEAD-only redirect check,
 * no GitHub API rate limit, zero background polling).
 */
public final class UpdateChecker {

    public static final String RELEASES_LATEST_URL = "https://github.com/mustafasahin0/RingBar/releases/latest";
    public static final String RELEASE_TAG_PREFIX  = "https://github.com/mustafasahin0/RingBar/releases/tag/";

    private UpdateChecker() {}

    public static int[] parseSemver(String s) {
        if (s == null) return null;
        String t = s.trim();
        if (t.isEmpty()) return null;
        if (t.charAt(0) == 'v' || t.charAt(0) == 'V') {
            t = t.substring(1);
        }
        String[] parts = t.split("\\.", -1);
        if (parts.length < 2 || parts.length > 3) return null;
        int[] nums = new int[3];
        for (int i = 0; i < parts.length; i++) {
            String p = parts[i];
            if (p.isEmpty() || p.length() > 3) return null;
            for (int j = 0; j < p.length(); j++) {
                char c = p.charAt(j);
                if (c < '0' || c > '9') return null;
            }
            int val = Integer.parseInt(p);
            if (val < 0 || val > 999) return null;
            nums[i] = val;
        }
        return nums;
    }

    public static boolean isVersionNewer(String candidate, String current) {
        int[] c = parseSemver(candidate);
        int[] r = parseSemver(current);
        if (c == null || r == null) return false;
        if (c[0] != r[0]) return c[0] > r[0];
        if (c[1] != r[1]) return c[1] > r[1];
        return c[2] > r[2];
    }

    public static String extractReleaseTagFromLocation(String locationHeader) {
        if (locationHeader == null) return null;
        String loc = locationHeader.trim();
        if (!loc.startsWith(RELEASE_TAG_PREFIX)) return null;
        String rest = loc.substring(RELEASE_TAG_PREFIX.length());
        int end = rest.length();
        for (int i = 0; i < rest.length(); i++) {
            char ch = rest.charAt(i);
            if (ch == '/' || ch == '?' || ch == '#' || ch == ' ' || ch == '\r' || ch == '\n') {
                end = i;
                break;
            }
        }
        String rawTag = rest.substring(0, end);
        int[] v = parseSemver(rawTag);
        if (v == null) return null;
        return String.format(Locale.US, "v%d.%d.%d", v[0], v[1], v[2]);
    }

    public static String fetchLatestVersionSync() {
        HttpURLConnection conn = null;
        try {
            URL url = new URL(RELEASES_LATEST_URL);
            conn = (HttpURLConnection) url.openConnection();
            conn.setRequestMethod("HEAD");
            conn.setInstanceFollowRedirects(false);
            conn.setConnectTimeout(4000);
            conn.setReadTimeout(6000);
            conn.setRequestProperty("User-Agent", "RingBar-Android");
            int code = conn.getResponseCode();
            if (code == HttpURLConnection.HTTP_MOVED_TEMP
                    || code == HttpURLConnection.HTTP_MOVED_PERM
                    || code == 307 || code == 308) {
                return extractReleaseTagFromLocation(conn.getHeaderField("Location"));
            }
            return null;
        } catch (Exception ignored) {
            return null;
        } finally {
            if (conn != null) conn.disconnect();
        }
    }
}
