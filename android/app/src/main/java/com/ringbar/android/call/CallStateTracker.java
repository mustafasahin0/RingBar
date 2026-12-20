package com.ringbar.android.call;

/**
 * Pure, testable call state machine handling Android 9+ double RINGING broadcasts
 * (first with null number, second with actual number) and ignoring outgoing calls.
 */
public final class CallStateTracker {

    public enum PhoneState {
        IDLE,
        RINGING,
        OFFHOOK
    }

    public static final class CallTransition {
        public final String eventId;
        public final String wireState; // "ringing", "answered", "missed", "ended"
        public final String number;
        public final String callerName;

        public CallTransition(String eventId, String wireState, String number, String callerName) {
            this.eventId = eventId;
            this.wireState = wireState;
            this.number = number;
            this.callerName = callerName;
        }
    }

    private PhoneState lastState = PhoneState.IDLE;
    private boolean trackedIncoming = false;
    private int sessionSeq = 0;
    private int updateSeq = 0;
    private String currentNumber = "";
    private String currentName = "";

    public synchronized boolean isRinging() {
        return lastState == PhoneState.RINGING && trackedIncoming;
    }

    /**
     * Processes a telephony state transition. Returns a CallTransition to emit, or null if ignored.
     */
    public synchronized CallTransition onPhoneState(PhoneState newState, String incomingNumber, String resolvedName, long nowMs) {
        String cleanNum = (incomingNumber != null) ? incomingNumber.trim() : "";
        String cleanName = (resolvedName != null) ? resolvedName.trim() : "";

        if (newState == PhoneState.RINGING) {
            if (lastState != PhoneState.RINGING) {
                // Brand new incoming call
                sessionSeq++;
                updateSeq = 1;
                lastState = PhoneState.RINGING;
                trackedIncoming = true;
                currentNumber = cleanNum;
                currentName = cleanName;
                return new CallTransition(makeId(nowMs), "ringing", currentNumber, currentName);
            } else {
                // Android 9+ second RINGING broadcast delivering the phone number!
                boolean enriched = false;
                if (!cleanNum.isEmpty() && currentNumber.isEmpty()) {
                    currentNumber = cleanNum;
                    enriched = true;
                }
                if (!cleanName.isEmpty() && currentName.isEmpty()) {
                    currentName = cleanName;
                    enriched = true;
                }
                if (enriched) {
                    updateSeq++;
                    return new CallTransition(makeId(nowMs), "ringing", currentNumber, currentName);
                }
                return null;
            }
        } else if (newState == PhoneState.OFFHOOK) {
            if (lastState == PhoneState.RINGING && trackedIncoming) {
                lastState = PhoneState.OFFHOOK;
                updateSeq++;
                return new CallTransition(makeId(nowMs), "answered", currentNumber, currentName);
            } else {
                // Outgoing call — do not alert Mac
                lastState = PhoneState.OFFHOOK;
                trackedIncoming = false;
                return null;
            }
        } else { // IDLE
            PhoneState prev = lastState;
            boolean wasIncoming = trackedIncoming;
            String num = currentNumber;
            String name = currentName;

            lastState = PhoneState.IDLE;
            trackedIncoming = false;
            currentNumber = "";
            currentName = "";

            if (wasIncoming && prev == PhoneState.RINGING) {
                updateSeq++;
                return new CallTransition(makeId(nowMs), "missed", num, name);
            } else if (wasIncoming && prev == PhoneState.OFFHOOK) {
                updateSeq++;
                return new CallTransition(makeId(nowMs), "ended", num, name);
            }
            return null;
        }
    }

    /**
     * Allows NotificationListenerService (CATEGORY_CALL) to enrich caller name if READ_CALL_LOG wasn't granted.
     */
    public synchronized CallTransition enrichRingingFromNotification(String callerName, long nowMs) {
        if (!isRinging() || callerName == null || callerName.trim().isEmpty()) {
            return null;
        }
        if (currentName.isEmpty()) {
            currentName = callerName.trim();
            updateSeq++;
            return new CallTransition(makeId(nowMs), "ringing", currentNumber, currentName);
        }
        return null;
    }

    public synchronized void reset() {
        lastState = PhoneState.IDLE;
        trackedIncoming = false;
        currentNumber = "";
        currentName = "";
    }

    private String makeId(long nowMs) {
        return "call-" + nowMs + "-" + sessionSeq + "-" + updateSeq;
    }
}
