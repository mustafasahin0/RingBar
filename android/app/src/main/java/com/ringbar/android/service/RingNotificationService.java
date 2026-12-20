package com.ringbar.android.service;

import android.app.KeyguardManager;
import android.app.Notification;
import android.app.Person;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Parcelable;
import android.os.PowerManager;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;

import com.ringbar.android.call.CallStateTracker;
import com.ringbar.android.crypto.PairingStore;
import com.ringbar.android.crypto.RingCrypto;
import com.ringbar.android.transport.LanTransport;
import com.ringbar.android.transport.TransportManager;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HashMap;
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

    private static final class ActiveVoipCall {
        final String callerName;
        final String appCallLabel;

        ActiveVoipCall(String callerName, String appCallLabel) {
            this.callerName = callerName;
            this.appCallLabel = appCallLabel;
        }
    }

    private final Map<String, ActiveVoipCall> activeVoipCalls = new HashMap<>(4);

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
        PairingStore store = tm.getStore();
        if (store.isForwardingPaused() || !store.hasPairedMacHint()) return;

        // 1. Smart handling for incoming-call notifications (stock dialers + VoIP apps)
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

        if (isCallCategory) {
            if (handleVoipCallNotification(sbn, notif, pkg, flags, tm, store)) {
                return;
            }
        }

        // 2. Early O(1) allowlist, ongoing, noisy-category, lock-state & silent-channel checks BEFORE parsing Bundle extras
        if (!store.isForwardNotificationsEnabled()
                || !NotificationFilter.shouldForward(pkg, store.isAppFilterEnabled(), store.getAllowedPackagesSnapshot())) {
            return;
        }

        if ((flags & Notification.FLAG_ONGOING_EVENT) != 0
                || (flags & Notification.FLAG_FOREGROUND_SERVICE) != 0) {
            return;
        }

        if (NotificationFilter.isNoisyCategory(notif.category)) {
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
        boolean hasProgress = extras.getInt(Notification.EXTRA_PROGRESS_MAX, 0) > 0
                || extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE, false);
        boolean hasMediaSession = extras.containsKey(Notification.EXTRA_MEDIA_SESSION);
        if (NotificationFilter.isNoisyNotification(notif.category, hasProgress, hasMediaSession)) {
            return;
        }

        String title = extractText(extras.getCharSequence(Notification.EXTRA_TITLE));
        String text = extractText(extras.getCharSequence(Notification.EXTRA_BIG_TEXT));
        if (text.isEmpty()) {
            text = extractText(extras.getCharSequence(Notification.EXTRA_TEXT));
        }
        String[] latestMsg = extractLatestMessagingEntry(extras);
        if (text.isEmpty() && latestMsg != null) {
            text = NotificationFilter.formatSenderMessage(title, latestMsg[0], latestMsg[1]);
        } else if (!text.isEmpty() && latestMsg != null && !latestMsg[0].isEmpty()
                && text.equals(latestMsg[1])) {
            text = NotificationFilter.formatSenderMessage(title, latestMsg[0], text);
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

        String rawKey = sbn.getKey();
        ActiveVoipCall endedVoip;
        synchronized (activeVoipCalls) {
            endedVoip = activeVoipCalls.remove(rawKey);
        }
        if (endedVoip != null) {
            long now = System.currentTimeMillis();
            String eventId = "voip-end-" + now + "-" + eventSeq.incrementAndGet();
            TransportManager.getInstance(this).dispatchCallEvent(
                    eventId,
                    "ended",
                    endedVoip.appCallLabel,
                    endedVoip.callerName,
                    now,
                    null
            );
            return;
        }

        String notifKey = stableNotifId(rawKey);
        boolean wasForwarded;
        synchronized (lastPostedDigest) {
            wasForwarded = lastPostedDigest.remove(notifKey) != null;
        }
        if (!wasForwarded) return;

        TransportManager tm = TransportManager.getInstance(this);
        PairingStore store = tm.getStore();
        // Never wake a worker thread or BLE radio just to sync notification dismissals off Wi-Fi
        if (store.isForwardingPaused() || !store.hasPairedMacHint() || !LanTransport.isOnWifi(this)) {
            return;
        }

        long now = System.currentTimeMillis();
        String eventId = notifKey + "-rm-" + now + "-" + eventSeq.incrementAndGet();
        tm.dispatchNotificationEvent(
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
    private boolean handleVoipCallNotification(StatusBarNotification sbn, Notification notif, String pkg,
                                               int flags, TransportManager tm, PairingStore store) {
        Bundle extras = notif.extras != null ? notif.extras : Bundle.EMPTY;
        int callType = extras.getInt("android.callType", NotificationFilter.CALL_TYPE_UNKNOWN);
        boolean hasFullScreenIntent = notif.fullScreenIntent != null;
        boolean isInsistent = (flags & Notification.FLAG_INSISTENT) != 0;
        boolean showsChronometer = extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER, false);

        String rawKey = sbn.getKey();
        ActiveVoipCall existing;
        synchronized (activeVoipCalls) {
            existing = activeVoipCalls.get(rawKey);
        }

        NotificationFilter.VoipCallAction action = NotificationFilter.classifyVoipCall(
                callType, hasFullScreenIntent, isInsistent, showsChronometer, existing != null);

        if (action == NotificationFilter.VoipCallAction.RINGING) {
            if (!store.isForwardCallsEnabled()) return true;
            String callerName = extractCallPersonName(extras);
            if (callerName.isEmpty()) {
                callerName = extractText(extras.getCharSequence(Notification.EXTRA_TITLE));
            }
            callerName = truncate(callerName, 80);
            boolean isVideo = extras.getBoolean("android.callIsVideo", false);
            String appCallLabel = truncate(resolveAppLabel(pkg) + (isVideo ? " Video" : " Call"), 48);

            boolean shouldDispatch;
            synchronized (activeVoipCalls) {
                ActiveVoipCall prev = activeVoipCalls.get(rawKey);
                if (prev == null) {
                    if (activeVoipCalls.size() >= 8) {
                        activeVoipCalls.clear();
                    }
                    activeVoipCalls.put(rawKey, new ActiveVoipCall(callerName, appCallLabel));
                    shouldDispatch = true;
                } else if (prev.callerName.isEmpty() && !callerName.isEmpty()) {
                    activeVoipCalls.put(rawKey, new ActiveVoipCall(callerName, appCallLabel));
                    shouldDispatch = true;
                } else {
                    shouldDispatch = false;
                }
            }
            if (shouldDispatch) {
                long now = System.currentTimeMillis();
                String eventId = "voip-" + now + "-" + eventSeq.incrementAndGet();
                tm.dispatchCallEvent(eventId, "ringing", appCallLabel, callerName, now, null);
            }
            return true;
        }

        if (action == NotificationFilter.VoipCallAction.ANSWERED) {
            ActiveVoipCall prev;
            synchronized (activeVoipCalls) {
                prev = activeVoipCalls.remove(rawKey);
            }
            if (prev != null) {
                long now = System.currentTimeMillis();
                String eventId = "voip-ans-" + now + "-" + eventSeq.incrementAndGet();
                tm.dispatchCallEvent(eventId, "answered", prev.appCallLabel, prev.callerName, now, null);
            }
            return true;
        }

        return false;
    }

    @SuppressWarnings("deprecation")
    private static String extractCallPersonName(Bundle extras) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                Parcelable p = extras.getParcelable("android.callPerson");
                if (p instanceof Person) {
                    CharSequence name = ((Person) p).getName();
                    if (name != null) return name.toString().trim();
                }
            } catch (Exception ignored) {
            }
        }
        return "";
    }

    /**
     * Extracts [sender, text] from the newest MessagingStyle message entry, or null if absent.
     */
    @SuppressWarnings("deprecation")
    private static String[] extractLatestMessagingEntry(Bundle extras) {
        try {
            Parcelable[] msgs = extras.getParcelableArray(Notification.EXTRA_MESSAGES);
            if (msgs != null && msgs.length > 0 && msgs[msgs.length - 1] instanceof Bundle) {
                Bundle last = (Bundle) msgs[msgs.length - 1];
                String text = extractText(last.getCharSequence("text"));
                String sender = extractText(last.getCharSequence("sender"));
                if (sender.isEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    Parcelable sp = last.getParcelable("sender_person");
                    if (sp instanceof Person) {
                        CharSequence name = ((Person) sp).getName();
                        if (name != null) sender = name.toString().trim();
                    }
                }
                if (!text.isEmpty()) {
                    return new String[]{sender, text};
                }
            }
        } catch (Exception ignored) {
        }
        return null;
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
