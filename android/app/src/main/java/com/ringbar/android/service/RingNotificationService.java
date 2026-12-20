package com.ringbar.android.service;

import android.app.KeyguardManager;
import android.app.Notification;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Parcelable;
import android.os.PowerManager;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;

import com.ringbar.android.call.CallStateTracker;
import com.ringbar.android.crypto.PairingStore;
import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.transport.TransportManager;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

public final class RingNotificationService extends NotificationListenerService {

    private static final int MAX_LABEL_CACHE = 32;
    private static final int MAX_DEDUPE_CACHE = 64;

    private static final Set<String> DIALER_PACKAGES = new HashSet<>(Arrays.asList(
            "com.android.dialer",
            "com.google.android.dialer",
            "com.samsung.android.dialer",
            "com.samsung.android.incallui",
            "com.android.incallui",
            "com.android.server.telecom",
            "com.oneplus.dialer",
            "com.miui.phone"
    ));

    private final Map<String, String> appLabelCache = new LinkedHashMap<String, String>(MAX_LABEL_CACHE, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
            return size() > MAX_LABEL_CACHE;
        }
    };

    private final AtomicInteger eventSeq = new AtomicInteger(0);

    private final Map<String, Integer> lastPostedDigest = new LinkedHashMap<String, Integer>(MAX_DEDUPE_CACHE, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, Integer> eldest) {
            return size() > MAX_DEDUPE_CACHE;
        }
    };

    @Override
    public void onNotificationPosted(StatusBarNotification sbn) {
        if (sbn == null) return;
        String pkg = sbn.getPackageName();
        if (pkg == null || pkg.equals(getPackageName())) return;

        Notification notif = sbn.getNotification();
        if (notif == null) return;

        // Skip group summaries (individual child notifications carry actual messages)
        int flags = notif.flags;
        if ((flags & Notification.FLAG_GROUP_SUMMARY) != 0) return;

        TransportManager tm = TransportManager.getInstance(this);

        // 1. Smart handling for incoming-call notifications (only reads EXTRA_TITLE while ringing)
        boolean isCallCategory = Notification.CATEGORY_CALL.equals(notif.category);
        if (isCallCategory && DIALER_PACKAGES.contains(pkg)) {
            if (tm.getCallStateTracker().isRinging()) {
                Bundle callExtras = notif.extras;
                String callerTitle = (callExtras != null)
                        ? extractText(callExtras.getCharSequence(Notification.EXTRA_TITLE))
                        : "";
                if (!callerTitle.isEmpty()) {
                    long now = System.currentTimeMillis();
                    CallStateTracker.CallTransition enriched = tm.getCallStateTracker()
                            .enrichRingingFromNotification(callerTitle, now);
                    if (enriched != null) {
                        tm.dispatchCallEvent(enriched.eventId, enriched.wireState,
                                enriched.number, enriched.callerName, now, null);
                    }
                }
            }
            return;
        }

        // 2. Early O(1) allowlist, ongoing, lock-state & silent-channel checks BEFORE parsing Bundle extras
        PairingStore store = tm.getStore();
        if (!store.isForwardNotificationsEnabled()
                || !NotificationFilter.shouldForward(pkg, store.isAppFilterEnabled(), store.getAllowedPackagesSnapshot())) {
            return;
        }

        if ((flags & Notification.FLAG_ONGOING_EVENT) != 0
                || (flags & Notification.FLAG_FOREGROUND_SERVICE) != 0) {
            return;
        }

        if (store.isScreenOffOnlyEnabled() && isPhoneUnlockedAndInteractive()) {
            return;
        }

        if (isSuppressedImportance(sbn.getKey(), store.isSkipSilentNotifsEnabled())) {
            return;
        }

        // 3. Only surviving notifications pay for Bundle extra parsing & string extraction
        Bundle extras = notif.extras != null ? notif.extras : Bundle.EMPTY;
        String title = extractText(extras.getCharSequence(Notification.EXTRA_TITLE));
        String text = extractText(extras.getCharSequence(Notification.EXTRA_BIG_TEXT));
        if (text.isEmpty()) {
            text = extractText(extras.getCharSequence(Notification.EXTRA_TEXT));
        }
        if (text.isEmpty()) {
            text = extractLatestMessagingText(extras);
        }
        if (text.isEmpty()) {
            CharSequence[] lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES);
            if (lines != null && lines.length > 0) {
                text = extractText(lines[lines.length - 1]);
            }
        }
        if (title.isEmpty()) {
            title = extractText(extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE));
        }

        if (title.isEmpty() && text.isEmpty()) {
            return;
        }

        // Truncate text cleanly so BLE & LAN packets stay tiny
        title = truncate(title, 120);
        text = truncate(text, 260);

        String notifKey = stableNotifId(sbn.getKey());
        int digest = (title + "\n" + text).hashCode();
        synchronized (lastPostedDigest) {
            Integer prev = lastPostedDigest.get(notifKey);
            if (prev != null && prev == digest) {
                return;
            }
            lastPostedDigest.put(notifKey, digest);
        }

        long now = System.currentTimeMillis();
        String eventId = notifKey + "-" + now + "-" + eventSeq.incrementAndGet();
        String appName = resolveAppLabel(pkg);
        tm.dispatchNotificationEvent(
                eventId,
                notifKey,
                "posted",
                appName,
                pkg,
                title,
                text,
                now
        );
    }

    @Override
    public void onNotificationRemoved(StatusBarNotification sbn) {
        if (sbn == null) return;
        String pkg = sbn.getPackageName();
        if (pkg == null || pkg.equals(getPackageName())) return;

        String notifKey = stableNotifId(sbn.getKey());
        boolean wasForwarded;
        synchronized (lastPostedDigest) {
            wasForwarded = lastPostedDigest.remove(notifKey) != null;
        }
        if (!wasForwarded) return;

        long now = System.currentTimeMillis();
        String eventId = notifKey + "-rm-" + now + "-" + eventSeq.incrementAndGet();
        TransportManager.getInstance(this).dispatchNotificationEvent(
                eventId,
                notifKey,
                "removed",
                "",
                pkg,
                "",
                "",
                now
        );
    }

    @SuppressWarnings("deprecation")
    private static String extractLatestMessagingText(Bundle extras) {
        try {
            Parcelable[] msgs = extras.getParcelableArray(Notification.EXTRA_MESSAGES);
            if (msgs != null && msgs.length > 0 && msgs[msgs.length - 1] instanceof Bundle) {
                Bundle last = (Bundle) msgs[msgs.length - 1];
                return extractText(last.getCharSequence("text"));
            }
        } catch (Exception ignored) {
        }
        return "";
    }

    private boolean isPhoneUnlockedAndInteractive() {
        try {
            PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
            if (pm == null || !pm.isInteractive()) return false;
            KeyguardManager km = (KeyguardManager) getSystemService(KEYGUARD_SERVICE);
            return km == null || !km.isKeyguardLocked();
        } catch (Exception ignored) {
            return false;
        }
    }

    private boolean isSuppressedImportance(String key, boolean skipSilent) {
        try {
            RankingMap map = getCurrentRanking();
            if (map == null) return false;
            Ranking ranking = new Ranking();
            if (map.getRanking(key, ranking)) {
                return NotificationFilter.shouldSuppressImportance(ranking.getImportance(), skipSilent);
            }
        } catch (Exception ignored) {
        }
        return false;
    }

    private String resolveAppLabel(String pkg) {
        synchronized (appLabelCache) {
            String cached = appLabelCache.get(pkg);
            if (cached != null) return cached;
        }
        String label = pkg;
        try {
            PackageManager pm = getPackageManager();
            ApplicationInfo info = pm.getApplicationInfo(pkg, 0);
            CharSequence cs = pm.getApplicationLabel(info);
            if (cs != null && cs.length() > 0) {
                label = cs.toString().trim();
            }
        } catch (Exception ignored) {
        }
        synchronized (appLabelCache) {
            appLabelCache.put(pkg, label);
        }
        return label;
    }

    private static String stableNotifId(String key) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] hash = md.digest(key.getBytes(StandardCharsets.UTF_8));
            return "n-" + RingCrypto.toHex(Arrays.copyOf(hash, 6));
        } catch (Exception e) {
            return "n-" + Integer.toHexString(key.hashCode());
        }
    }

    private static String extractText(CharSequence cs) {
        return cs != null ? cs.toString().trim() : "";
    }

    private static String truncate(String s, int max) {
        if (s.length() <= max) return s;
        return s.substring(0, max - 1) + "…";
    }
}
