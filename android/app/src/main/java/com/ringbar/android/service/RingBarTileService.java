package com.ringbar.android.service;

import android.os.Build;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;

import com.ringbar.android.crypto.PairingStore;
import com.ringbar.android.transport.TransportManager;

/**
 * Pure Android Framework Quick Settings tile for one-tap Pause/Resume of RingBar forwarding.
 * Bound by SystemUI only while the Quick Settings shade is open (0 idle RAM / 0 idle CPU).
 */
public final class RingBarTileService extends TileService {

    @Override
    public void onStartListening() {
        super.onStartListening();
        syncTileState();
    }

    @Override
    public void onClick() {
        super.onClick();
        PairingStore store = TransportManager.getInstance(this).getStore();
        if (!store.hasPairedMacHint()) {
            syncTileState();
            return;
        }
        store.setForwardingPaused(!store.isForwardingPaused());
        syncTileState();
    }

    private void syncTileState() {
        Tile tile = getQsTile();
        if (tile == null) return;

        PairingStore store = TransportManager.getInstance(this).getStore();
        if (!store.hasPairedMacHint()) {
            tile.setState(Tile.STATE_UNAVAILABLE);
            tile.setLabel("RingBar");
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                tile.setSubtitle("Not paired");
            }
        } else if (store.isForwardingPaused()) {
            tile.setState(Tile.STATE_INACTIVE);
            tile.setLabel("RingBar");
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                tile.setSubtitle("Paused");
            }
        } else {
            tile.setState(Tile.STATE_ACTIVE);
            tile.setLabel("RingBar");
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                tile.setSubtitle("Active");
            }
        }
        tile.updateTile();
    }
}
