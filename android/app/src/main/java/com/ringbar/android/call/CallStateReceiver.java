package com.ringbar.android.call;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.provider.ContactsContract;
import android.telephony.TelephonyManager;

import com.ringbar.android.transport.TransportManager;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class CallStateReceiver extends BroadcastReceiver {

    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor();

    @Override
    @SuppressWarnings("deprecation")
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !TelephonyManager.ACTION_PHONE_STATE_CHANGED.equals(intent.getAction())) {
            return;
        }
        String stateStr = intent.getStringExtra(TelephonyManager.EXTRA_STATE);
        if (stateStr == null) return;

        CallStateTracker.PhoneState parsedState;
        if (TelephonyManager.EXTRA_STATE_RINGING.equals(stateStr)) {
            parsedState = CallStateTracker.PhoneState.RINGING;
        } else if (TelephonyManager.EXTRA_STATE_OFFHOOK.equals(stateStr)) {
            parsedState = CallStateTracker.PhoneState.OFFHOOK;
        } else if (TelephonyManager.EXTRA_STATE_IDLE.equals(stateStr)) {
            parsedState = CallStateTracker.PhoneState.IDLE;
        } else {
            return;
        }

        String rawNumber = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER);
        final Context appCtx = context.getApplicationContext();
        final PendingResult pendingResult = goAsync();

        WORKER.execute(() -> {
            try {
                String resolvedName = "";
                if (parsedState == CallStateTracker.PhoneState.RINGING
                        && rawNumber != null && !rawNumber.trim().isEmpty()) {
                    resolvedName = resolveContactName(appCtx, rawNumber.trim());
                }

                TransportManager tm = TransportManager.getInstance(appCtx);
                long now = System.currentTimeMillis();
                CallStateTracker.CallTransition transition = tm.getCallStateTracker()
                        .onPhoneState(parsedState, rawNumber, resolvedName, now);

                if (transition != null) {
                    tm.dispatchCallEvent(
                            transition.eventId,
                            transition.wireState,
                            transition.number,
                            transition.callerName,
                            now,
                            pendingResult::finish
                    );
                } else {
                    pendingResult.finish();
                }
            } catch (Exception ignored) {
                pendingResult.finish();
            }
        });
    }

    private static String resolveContactName(Context context, String phoneNumber) {
        if (context.checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            return "";
        }
        Uri uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(phoneNumber));
        String[] projection = new String[]{ContactsContract.PhoneLookup.DISPLAY_NAME};
        try (Cursor cursor = context.getContentResolver().query(uri, projection, null, null, null)) {
            if (cursor != null && cursor.moveToFirst()) {
                String name = cursor.getString(0);
                return name != null ? name.trim() : "";
            }
        } catch (Exception ignored) {
        }
        return "";
    }
}
