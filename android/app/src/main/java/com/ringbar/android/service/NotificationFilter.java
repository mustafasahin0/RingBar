package com.ringbar.android.service;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * Pure, zero-bitmap per-app notification allowlist filter and picker sorting helpers.
 */
public final class NotificationFilter {

    private static final Set<String> RECOMMENDED_PACKAGES = Collections.unmodifiableSet(new HashSet<>(Arrays.asList(
            // SMS / Messages
            "com.google.android.apps.messaging",
            "com.samsung.android.messaging",
            "com.android.mms",
            "com.android.messaging",
            // Phone / Dialer (missed calls & voicemail notifications)
            "com.google.android.dialer",
            "com.samsung.android.dialer",
            "com.android.dialer",
            // Popular messaging apps
            "com.whatsapp",
            "com.whatsapp.w4b",
            "org.telegram.messenger",
            "org.thoughtcrime.securesms"
    )));

    private NotificationFilter() {}

    public static final class AppEntry {
        public final String label;
        public final String packageName;

        public AppEntry(String label, String packageName) {
            this.label = (label != null && !label.trim().isEmpty()) ? label.trim() : packageName;
            this.packageName = packageName;
        }
    }

    // Mirrors Android NotificationManager importance levels for pure JVM testing
    public static final int IMPORTANCE_MIN = 1;
    public static final int IMPORTANCE_LOW = 2;

    /**
     * O(1) allowlist check invoked in RingNotificationService before text extraction or encryption.
     */
    public static boolean shouldForward(String packageName, boolean filterEnabled, Set<String> allowedPackages) {
        if (packageName == null || packageName.isEmpty()) return false;
        if (!filterEnabled) return true;
        return allowedPackages != null && allowedPackages.contains(packageName);
    }

    /**
     * Suppresses background/silent channels while preserving IMPORTANCE_UNSPECIFIED (-1000).
     */
    public static boolean shouldSuppressImportance(int importance, boolean skipSilent) {
        if (importance < 0) return false;
        return skipSilent ? (importance <= IMPORTANCE_LOW) : (importance <= IMPORTANCE_MIN);
    }

    public static Set<String> recommendedPackages() {
        return RECOMMENDED_PACKAGES;
    }

    /**
     * Filters apps by case-insensitive query (matching label or package name) and sorts
     * selected apps first, then alphabetically by label.
     */
    public static List<AppEntry> filterAndSortApps(List<AppEntry> allApps, Set<String> selectedPackages, String query) {
        String q = (query != null) ? query.trim().toLowerCase(Locale.US) : "";
        Set<String> sel = (selectedPackages != null) ? selectedPackages : Collections.emptySet();

        List<AppEntry> out = new ArrayList<>(allApps.size());
        for (AppEntry entry : allApps) {
            if (q.isEmpty()
                    || entry.label.toLowerCase(Locale.US).contains(q)
                    || entry.packageName.toLowerCase(Locale.US).contains(q)) {
                out.add(entry);
            }
        }

        out.sort((a, b) -> {
            boolean sa = sel.contains(a.packageName);
            boolean sb = sel.contains(b.packageName);
            if (sa != sb) return sa ? -1 : 1;
            int cmp = a.label.compareToIgnoreCase(b.label);
            if (cmp != 0) return cmp;
            return a.packageName.compareToIgnoreCase(b.packageName);
        });
        return out;
    }
}
