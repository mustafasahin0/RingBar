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

    // Mirrors Notification.CallStyle.CALL_TYPE_* constants (API 31+) for pure JVM testing
    public static final int CALL_TYPE_UNKNOWN = 0;
    public static final int CALL_TYPE_INCOMING = 1;
    public static final int CALL_TYPE_ONGOING = 2;
    public static final int CALL_TYPE_SCREENING = 3;

    public enum VoipCallAction {
        RINGING,
        ANSWERED,
        IGNORE
    }

    private static final Set<String> NOISY_CATEGORIES = Collections.unmodifiableSet(new HashSet<>(Arrays.asList(
            "transport",
            "progress",
            "sys",
            "service",
            "status"
    )));

    /**
     * Classifies a non-dialer CATEGORY_CALL notification (WhatsApp, Telegram, Signal, Meet, etc.)
     * into RINGING, ANSWERED (when an active ringing key transitions to ongoing), or IGNORE.
     */
    public static VoipCallAction classifyVoipCall(int callType,
                                                  boolean hasFullScreenIntent,
                                                  boolean isInsistent,
                                                  boolean showsChronometer,
                                                  boolean isAlreadyTracked) {
        if (callType == CALL_TYPE_INCOMING) {
            return VoipCallAction.RINGING;
        }
        if (callType == CALL_TYPE_ONGOING || callType == CALL_TYPE_SCREENING) {
            return isAlreadyTracked ? VoipCallAction.ANSWERED : VoipCallAction.IGNORE;
        }
        if (showsChronometer) {
            return isAlreadyTracked ? VoipCallAction.ANSWERED : VoipCallAction.IGNORE;
        }
        if (hasFullScreenIntent || isInsistent) {
            return VoipCallAction.RINGING;
        }
        return isAlreadyTracked ? VoipCallAction.ANSWERED : VoipCallAction.IGNORE;
    }

    /**
     * Fast category-only noise check invoked before parsing Bundle extras.
     */
    public static boolean isNoisyCategory(String category) {
        return category != null && NOISY_CATEGORIES.contains(category);
    }

    /**
     * Suppresses media controllers, download/upload progress bars, and background system categories
     * without skipping FLAG_LOCAL_ONLY (so allowlisted banking/2FA alerts are never dropped).
     */
    public static boolean isNoisyNotification(String category, boolean hasProgress, boolean hasMediaSession) {
        return isNoisyCategory(category) || hasProgress || hasMediaSession;
    }

    /**
     * Prepends sender attribution in group chats without duplicating when title already equals sender
     * or when the message text already starts with "Sender:".
     */
    public static String formatSenderMessage(String title, String sender, String text) {
        String cleanText = (text != null) ? text.trim() : "";
        String cleanSender = (sender != null) ? sender.trim() : "";
        if (cleanText.isEmpty() || cleanSender.isEmpty()) {
            return cleanText;
        }
        String cleanTitle = (title != null) ? title.trim() : "";
        if (!cleanTitle.isEmpty() && cleanTitle.equalsIgnoreCase(cleanSender)) {
            return cleanText;
        }
        String lowerText = cleanText.toLowerCase(Locale.US);
        String lowerSender = cleanSender.toLowerCase(Locale.US);
        if (lowerText.startsWith(lowerSender + ":") || lowerText.startsWith(lowerSender + " :")) {
            return cleanText;
        }
        return cleanSender + ": " + cleanText;
    }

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
