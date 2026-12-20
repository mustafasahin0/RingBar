package com.ringbar.android.ui;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.AlertDialog;
import android.app.NotificationManager;
import android.bluetooth.BluetoothDevice;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.PowerManager;
import android.provider.Settings;
import android.service.quicksettings.TileService;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.View;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import com.ringbar.android.R;
import com.ringbar.android.crypto.PairingStore;
import com.ringbar.android.service.NotificationFilter;
import com.ringbar.android.service.RingBarTileService;
import com.ringbar.android.service.RingNotificationService;
import com.ringbar.android.transport.BleTransport;
import com.ringbar.android.transport.LanTransport;
import com.ringbar.android.transport.TransportManager;
import com.ringbar.android.update.UpdateChecker;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

public final class MainActivity extends Activity {

    private static final int REQ_PERMS_PHONE = 101;
    private static final int REQ_PERMS_CONTACTS = 102;
    private static final int REQ_PERMS_BLE = 103;

    private TransportManager transport;
    private PairingStore store;

    private TextView txtPairedTitle;
    private TextView txtPairedDetail;
    private Button btnPing;
    private Button btnUnpair;

    private Switch swPauseAll;
    private Switch swCalls;
    private Switch swNotifs;
    private Switch swAppFilter;
    private Button btnChooseApps;
    private Switch swScreenOffOnly;
    private Switch swSkipSilent;
    private Switch swBle;

    private Button btnPermNotif;
    private Button btnPermPhone;
    private Button btnPermContacts;
    private Button btnPermBle;
    private Button btnPermBattery;

    private Button btnScan;
    private LinearLayout discoveredContainer;
    private EditText edtManualEndpoint;
    private Button btnManualPair;

    private LinearLayout sasBox;
    private TextView txtSasTitle;
    private TextView txtSasCode;
    private TextView txtSasHint;

    private TextView txtVersion;
    private Button btnCheckUpdates;
    private String currentVersionTag = "v1.0.0";
    private String availableUpdateTag = null;
    private boolean checkingUpdates = false;
    private final ExecutorService updateExecutor = createTimeoutExecutor();

    private static ExecutorService createTimeoutExecutor() {
        ThreadPoolExecutor exec = new ThreadPoolExecutor(
                0, 1, 15L, TimeUnit.SECONDS, new LinkedBlockingQueue<>());
        exec.allowCoreThreadTimeOut(true);
        return exec;
    }

    private boolean scanning = false;
    private final Map<String, DiscoveredEntry> discoveredMacs = new LinkedHashMap<>();

    private static final class DiscoveredEntry {
        final String key;
        final String displayTitle;
        final String subtitle;
        final LanTransport.Endpoint lanEndpoint;
        final BluetoothDevice bleDevice;

        DiscoveredEntry(String key, String title, String subtitle,
                        LanTransport.Endpoint lanEndpoint, BluetoothDevice bleDevice) {
            this.key = key;
            this.displayTitle = title;
            this.subtitle = subtitle;
            this.lanEndpoint = lanEndpoint;
            this.bleDevice = bleDevice;
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);

        transport = TransportManager.getInstance(this);
        store = transport.getStore();

        bindViews();
        currentVersionTag = loadInstalledVersionTag();
        txtVersion.setText("RingBar " + currentVersionTag);
        wireActions();
        runUpdateCheck(false);
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        updateExecutor.shutdownNow();
    }

    @Override
    protected void onResume() {
        super.onResume();
        refreshUi();
    }

    @Override
    protected void onPause() {
        super.onPause();
        stopScanning();
    }

    private void bindViews() {
        txtPairedTitle = findViewById(R.id.txt_paired_title);
        txtPairedDetail = findViewById(R.id.txt_paired_detail);
        btnPing = findViewById(R.id.btn_ping);
        btnUnpair = findViewById(R.id.btn_unpair);

        swPauseAll = findViewById(R.id.sw_pause_all);
        swCalls = findViewById(R.id.sw_calls);
        swNotifs = findViewById(R.id.sw_notifs);
        swAppFilter = findViewById(R.id.sw_app_filter);
        btnChooseApps = findViewById(R.id.btn_choose_apps);
        swScreenOffOnly = findViewById(R.id.sw_screen_off_only);
        swSkipSilent = findViewById(R.id.sw_skip_silent);
        swBle = findViewById(R.id.sw_ble);

        btnPermNotif = findViewById(R.id.btn_perm_notif);
        btnPermPhone = findViewById(R.id.btn_perm_phone);
        btnPermContacts = findViewById(R.id.btn_perm_contacts);
        btnPermBle = findViewById(R.id.btn_perm_ble);
        btnPermBattery = findViewById(R.id.btn_perm_battery);

        btnScan = findViewById(R.id.btn_scan);
        discoveredContainer = findViewById(R.id.discovered_container);
        edtManualEndpoint = findViewById(R.id.edt_manual_endpoint);
        btnManualPair = findViewById(R.id.btn_manual_pair);

        sasBox = findViewById(R.id.sas_box);
        txtSasTitle = findViewById(R.id.txt_sas_title);
        txtSasCode = findViewById(R.id.txt_sas_code);
        txtSasHint = findViewById(R.id.txt_sas_hint);

        txtVersion = findViewById(R.id.txt_version);
        btnCheckUpdates = findViewById(R.id.btn_check_updates);
    }

    private void wireActions() {
        swPauseAll.setChecked(store.isForwardingPaused());
        swPauseAll.setOnCheckedChangeListener((btn, checked) -> {
            store.setForwardingPaused(checked);
            refreshAppFilterUi();
            requestTileRefresh();
        });

        swCalls.setChecked(store.isForwardCallsEnabled());
        swCalls.setOnCheckedChangeListener((btn, checked) -> store.setForwardCallsEnabled(checked));

        swNotifs.setChecked(store.isForwardNotificationsEnabled());
        swNotifs.setOnCheckedChangeListener((btn, checked) -> {
            store.setForwardNotificationsEnabled(checked);
            refreshAppFilterUi();
        });

        swAppFilter.setChecked(store.isAppFilterEnabled());
        swAppFilter.setOnCheckedChangeListener((btn, checked) -> {
            store.setAppFilterEnabled(checked);
            refreshAppFilterUi();
            if (checked && store.getAllowedPackagesSnapshot().isEmpty()) {
                openAppPickerDialog(true);
            }
        });

        btnChooseApps.setOnClickListener(v -> openAppPickerDialog(false));

        swScreenOffOnly.setChecked(store.isScreenOffOnlyEnabled());
        swScreenOffOnly.setOnCheckedChangeListener((btn, checked) -> store.setScreenOffOnlyEnabled(checked));

        swSkipSilent.setChecked(store.isSkipSilentNotifsEnabled());
        swSkipSilent.setOnCheckedChangeListener((btn, checked) -> store.setSkipSilentNotifsEnabled(checked));

        swBle.setChecked(store.isBleFallbackEnabled());
        swBle.setOnCheckedChangeListener((btn, checked) -> store.setBleFallbackEnabled(checked));

        btnPing.setOnClickListener(v -> {
            btnPing.setEnabled(false);
            btnPing.setText("Sending…");
            transport.sendTestPing((ok, via) -> runOnUiThread(() -> {
                btnPing.setEnabled(true);
                btnPing.setText("Test Ping");
                Toast.makeText(this,
                        ok ? ("Delivered via " + via) : "Mac unreachable (check Wi-Fi or Bluetooth)",
                        Toast.LENGTH_SHORT).show();
                refreshStatusCard();
            }));
        });

        btnUnpair.setOnClickListener(v -> {
            PairingStore.PairedMac paired = store.getPairedMac();
            String macName = (paired != null && paired.macName != null) ? paired.macName : "this Mac";
            new AlertDialog.Builder(this)
                    .setTitle("Unpair " + macName + "?")
                    .setMessage("You will need to pair again to forward incoming calls and notifications.")
                    .setPositiveButton("Unpair", (d, which) -> {
                        store.clearPairing();
                        transport.getLanTransport().closePooledSocket();
                        transport.getBleTransport().clearCachedTarget();
                        refreshUi();
                        requestTileRefresh();
                        Toast.makeText(this, "Unpaired", Toast.LENGTH_SHORT).show();
                    })
                    .setNegativeButton("Cancel", null)
                    .show();
        });

        btnPermNotif.setOnClickListener(v ->
                startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)));

        btnPermPhone.setOnClickListener(v ->
                requestPermissions(new String[]{
                        Manifest.permission.READ_PHONE_STATE,
                        Manifest.permission.READ_CALL_LOG
                }, REQ_PERMS_PHONE));

        btnPermContacts.setOnClickListener(v ->
                requestPermissions(new String[]{Manifest.permission.READ_CONTACTS}, REQ_PERMS_CONTACTS));

        btnPermBle.setOnClickListener(v -> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                requestPermissions(new String[]{
                        Manifest.permission.BLUETOOTH_SCAN,
                        Manifest.permission.BLUETOOTH_CONNECT
                }, REQ_PERMS_BLE);
            } else {
                requestPermissions(new String[]{Manifest.permission.ACCESS_FINE_LOCATION}, REQ_PERMS_BLE);
            }
        });

        btnPermBattery.setOnClickListener(v -> openBatteryOptimizationSettings());

        btnScan.setOnClickListener(v -> {
            if (scanning) {
                stopScanning();
            } else {
                startScanning();
            }
        });

        btnManualPair.setOnClickListener(v -> {
            String raw = edtManualEndpoint.getText().toString().trim();
            int colon = raw.lastIndexOf(':');
            if (colon <= 0 || colon >= raw.length() - 1) {
                Toast.makeText(this, "Enter IP:Port (e.g. 192.168.1.42:54321)", Toast.LENGTH_SHORT).show();
                return;
            }
            String host = raw.substring(0, colon).trim();
            int port;
            try {
                port = Integer.parseInt(raw.substring(colon + 1).trim());
            } catch (NumberFormatException e) {
                Toast.makeText(this, "Invalid port number", Toast.LENGTH_SHORT).show();
                return;
            }
            beginLanPairing(host, port);
        });

        btnCheckUpdates.setOnClickListener(v -> {
            if (availableUpdateTag != null) {
                startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(UpdateChecker.RELEASES_LATEST_URL)));
            } else {
                runUpdateCheck(true);
            }
        });
    }

    private String loadInstalledVersionTag() {
        try {
            String ver = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
            if (ver != null && !ver.isEmpty()) {
                return (ver.startsWith("v") || ver.startsWith("V")) ? ver : ("v" + ver);
            }
        } catch (Exception ignored) {
        }
        return "v1.0.0";
    }

    private void runUpdateCheck(boolean interactive) {
        if (checkingUpdates) return;
        checkingUpdates = true;
        if (interactive) {
            btnCheckUpdates.setEnabled(false);
            btnCheckUpdates.setText("Checking…");
        }
        updateExecutor.execute(() -> {
            String latest = UpdateChecker.fetchLatestVersionSync();
            boolean newer = latest != null && UpdateChecker.isVersionNewer(latest, currentVersionTag);
            runOnUiThread(() -> {
                checkingUpdates = false;
                btnCheckUpdates.setEnabled(true);
                if (newer) {
                    availableUpdateTag = latest;
                    txtVersion.setText("RingBar " + currentVersionTag + " → " + latest);
                    btnCheckUpdates.setText("Download " + latest);
                } else if (latest != null) {
                    availableUpdateTag = null;
                    txtVersion.setText("RingBar " + currentVersionTag + (interactive ? " (Up to date)" : ""));
                    btnCheckUpdates.setText(interactive ? "Up to Date" : "Check for Updates");
                } else if (interactive) {
                    btnCheckUpdates.setText("Offline — Retry");
                    Toast.makeText(MainActivity.this,
                            "Could not check GitHub Releases", Toast.LENGTH_SHORT).show();
                }
            });
        });
    }

    private void refreshUi() {
        refreshStatusCard();
        refreshAppFilterUi();
        refreshPermissions();
    }

    private void refreshAppFilterUi() {
        boolean paused = store.isForwardingPaused();
        if (swPauseAll.isChecked() != paused) {
            swPauseAll.setChecked(paused);
        }
        boolean notifsOn = !paused && store.isForwardNotificationsEnabled();
        boolean filterOn = store.isAppFilterEnabled();
        int count = store.getAllowedPackagesSnapshot().size();

        swCalls.setEnabled(!paused);
        swCalls.setAlpha(paused ? 0.45f : 1.0f);
        swNotifs.setEnabled(!paused);
        swNotifs.setAlpha(paused ? 0.45f : 1.0f);
        swAppFilter.setEnabled(notifsOn);
        btnChooseApps.setEnabled(notifsOn);
        btnChooseApps.setAlpha(notifsOn ? 1.0f : 0.45f);
        swScreenOffOnly.setEnabled(notifsOn);
        swScreenOffOnly.setAlpha(notifsOn ? 1.0f : 0.45f);
        swSkipSilent.setEnabled(notifsOn);
        swSkipSilent.setAlpha(notifsOn ? 1.0f : 0.45f);

        if (!filterOn) {
            btnChooseApps.setText("Choose Apps… (All apps)");
        } else if (count == 0) {
            btnChooseApps.setText("Choose Apps… (None selected)");
        } else if (count == 1) {
            btnChooseApps.setText("Choose Apps… (1 app selected)");
        } else {
            btnChooseApps.setText("Choose Apps… (" + count + " apps selected)");
        }
    }

    private void openAppPickerDialog(boolean preselectRecommendedIfEmpty) {
        btnChooseApps.setEnabled(false);
        btnChooseApps.setText("Loading apps…");

        updateExecutor.execute(() -> {
            List<NotificationFilter.AppEntry> allApps = loadLaunchableAppsTextOnly();
            Set<String> draftSelected = store.getAllowedPackagesCopy();
            if (preselectRecommendedIfEmpty && draftSelected.isEmpty()) {
                Set<String> rec = NotificationFilter.recommendedPackages();
                for (NotificationFilter.AppEntry e : allApps) {
                    if (rec.contains(e.packageName)) {
                        draftSelected.add(e.packageName);
                    }
                }
            }
            runOnUiThread(() -> {
                refreshAppFilterUi();
                if (!isFinishing() && !isDestroyed()) {
                    showAppPickerDialog(allApps, draftSelected);
                }
            });
        });
    }

    private List<NotificationFilter.AppEntry> loadLaunchableAppsTextOnly() {
        PackageManager pm = getPackageManager();
        Intent mainIntent = new Intent(Intent.ACTION_MAIN);
        mainIntent.addCategory(Intent.CATEGORY_LAUNCHER);

        Map<String, String> byPkg = new HashMap<>();
        String myPkg = getPackageName();
        try {
            List<ResolveInfo> resolved = pm.queryIntentActivities(mainIntent, 0);
            for (ResolveInfo ri : resolved) {
                if (ri.activityInfo == null) continue;
                String pkg = ri.activityInfo.packageName;
                if (pkg == null || pkg.equals(myPkg) || byPkg.containsKey(pkg)) continue;
                CharSequence cs = ri.loadLabel(pm);
                String label = (cs != null && cs.length() > 0) ? cs.toString().trim() : pkg;
                byPkg.put(pkg, label);
            }
        } catch (Exception ignored) {
        }

        // Preserve any already-allowed package even if it has no launcher icon
        for (String savedPkg : store.getAllowedPackagesSnapshot()) {
            if (!byPkg.containsKey(savedPkg)) {
                String label = savedPkg;
                try {
                    CharSequence cs = pm.getApplicationLabel(pm.getApplicationInfo(savedPkg, 0));
                    if (cs != null && cs.length() > 0) label = cs.toString().trim();
                } catch (Exception ignored) {
                }
                byPkg.put(savedPkg, label);
            }
        }

        // Disambiguate duplicate app names with package name only when needed
        Map<String, Integer> labelCounts = new HashMap<>();
        for (String label : byPkg.values()) {
            String key = label.toLowerCase();
            Integer c = labelCounts.get(key);
            labelCounts.put(key, c == null ? 1 : c + 1);
        }

        List<NotificationFilter.AppEntry> result = new ArrayList<>(byPkg.size());
        for (Map.Entry<String, String> e : byPkg.entrySet()) {
            String label = e.getValue();
            Integer c = labelCounts.get(label.toLowerCase());
            if (c != null && c > 1) {
                label = label + " (" + e.getKey() + ")";
            }
            result.add(new NotificationFilter.AppEntry(label, e.getKey()));
        }
        return result;
    }

    private void showAppPickerDialog(List<NotificationFilter.AppEntry> allApps, Set<String> draftSelected) {
        float density = getResources().getDisplayMetrics().density;
        int pad = (int) (16 * density);

        LinearLayout container = new LinearLayout(this);
        container.setOrientation(LinearLayout.VERTICAL);
        container.setPadding(pad, (int) (8 * density), pad, 0);

        EditText searchBox = new EditText(this);
        searchBox.setHint("Search apps (e.g. Messages, WhatsApp)…");
        searchBox.setSingleLine(true);
        container.addView(searchBox);

        ListView listView = new ListView(this);
        listView.setChoiceMode(ListView.CHOICE_MODE_MULTIPLE);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, (int) (360 * density));
        listView.setLayoutParams(lp);
        container.addView(listView);

        final List<NotificationFilter.AppEntry> visibleApps = new ArrayList<>();
        final List<String> visibleLabels = new ArrayList<>();
        final ArrayAdapter<String> adapter = new ArrayAdapter<>(
                this, android.R.layout.simple_list_item_multiple_choice, visibleLabels);
        listView.setAdapter(adapter);

        Runnable refreshList = () -> {
            String q = searchBox.getText() != null ? searchBox.getText().toString() : "";
            List<NotificationFilter.AppEntry> filtered =
                    NotificationFilter.filterAndSortApps(allApps, draftSelected, q);
            visibleApps.clear();
            visibleApps.addAll(filtered);
            visibleLabels.clear();
            for (NotificationFilter.AppEntry e : visibleApps) {
                visibleLabels.add(e.label);
            }
            adapter.notifyDataSetChanged();
            for (int i = 0; i < visibleApps.size(); i++) {
                listView.setItemChecked(i, draftSelected.contains(visibleApps.get(i).packageName));
            }
        };

        listView.setOnItemClickListener((parent, view, position, id) -> {
            if (position < 0 || position >= visibleApps.size()) return;
            String pkg = visibleApps.get(position).packageName;
            if (listView.isItemChecked(position)) {
                draftSelected.add(pkg);
            } else {
                draftSelected.remove(pkg);
            }
        });

        searchBox.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
            @Override public void afterTextChanged(Editable s) { refreshList.run(); }
        });

        refreshList.run();

        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("Forward Notifications From")
                .setView(container)
                .setPositiveButton("Save", (d, which) -> {
                    store.setAllowedPackages(draftSelected);
                    store.setAppFilterEnabled(true);
                    swAppFilter.setChecked(true);
                    refreshAppFilterUi();
                    Toast.makeText(this,
                            draftSelected.isEmpty()
                                    ? "No apps selected (notifications paused)"
                                    : ("Forwarding from " + draftSelected.size() + " app(s)"),
                            Toast.LENGTH_SHORT).show();
                })
                .setNeutralButton("Clear All", null)
                .setNegativeButton("Cancel", null)
                .create();

        dialog.show();
        Button clearBtn = dialog.getButton(AlertDialog.BUTTON_NEUTRAL);
        if (clearBtn != null) {
            clearBtn.setOnClickListener(v -> {
                draftSelected.clear();
                for (int i = 0; i < visibleApps.size(); i++) {
                    listView.setItemChecked(i, false);
                }
            });
        }
    }

    private void refreshStatusCard() {
        PairingStore.PairedMac paired = store.getPairedMac();
        if (paired != null) {
            txtPairedTitle.setText("Paired with " + paired.macName);
            String lastVia = store.getLastTransport();
            long lastTs = store.getLastDeliveryTs();
            StringBuilder sb = new StringBuilder();
            if (lastVia != null && lastTs > 0) {
                sb.append("Last alert: ").append(lastVia).append(" (").append(relativeTime(lastTs)).append(")");
            } else {
                sb.append("Ready to mirror calls & notifications");
            }
            String host = store.getLastHost();
            int port = store.getLastPort();
            if (host != null && port > 0) {
                sb.append("\nLAN: ").append(host).append(":").append(port);
            }
            txtPairedDetail.setText(sb.toString());
            btnPing.setVisibility(View.VISIBLE);
            btnUnpair.setVisibility(View.VISIBLE);
        } else {
            txtPairedTitle.setText("Not Paired");
            txtPairedDetail.setText("Tap \"Scan for Nearby Macs\" below or enter your Mac's LAN IP:Port.");
            btnPing.setVisibility(View.GONE);
            btnUnpair.setVisibility(View.GONE);
        }
    }

    private void refreshPermissions() {
        boolean notifOk = isNotificationListenerEnabled();
        boolean phoneOk = checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED;
        boolean contactsOk = checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED;
        boolean bleOk = BleTransport.hasBlePermissions(this);
        boolean batteryOk = isIgnoringBatteryOptimizations();

        stylePermButton(btnPermNotif, "Notification Access (App Alerts)", notifOk);
        stylePermButton(btnPermPhone, "Phone & Call Log (Incoming Number)", phoneOk);
        stylePermButton(btnPermContacts, "Contacts (Caller Name Lookup)", contactsOk);
        stylePermButton(btnPermBle, "Bluetooth (Off-Wi-Fi Fallback)", bleOk);
        stylePermButton(btnPermBattery, "Unrestricted Battery (Instant Alerts)", batteryOk);
    }

    private void stylePermButton(Button btn, String label, boolean granted) {
        btn.setText((granted ? "✓  " : "⚠  ") + label);
        btn.setAlpha(granted ? 0.65f : 1.0f);
    }

    private boolean isNotificationListenerEnabled() {
        ComponentName cn = new ComponentName(this, RingNotificationService.class);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
            if (nm != null) {
                return nm.isNotificationListenerAccessGranted(cn);
            }
        }
        String enabled = Settings.Secure.getString(getContentResolver(), "enabled_notification_listeners");
        return enabled != null && (enabled.contains(cn.flattenToString()) || enabled.contains(getPackageName()));
    }

    private boolean isIgnoringBatteryOptimizations() {
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        return pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());
    }

    @SuppressLint("BatteryLife")
    private void openBatteryOptimizationSettings() {
        try {
            Intent intent = new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS);
            intent.setData(Uri.parse("package:" + getPackageName()));
            startActivity(intent);
        } catch (Exception e) {
            startActivity(new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS));
        }
    }

    private void startScanning() {
        scanning = true;
        discoveredMacs.clear();
        renderDiscoveredList();
        btnScan.setText("Stop Scanning");

        transport.getLanTransport().startDiscovery(this, endpoint -> runOnUiThread(() -> {
            String key = "wifi:" + endpoint.host + ":" + endpoint.port;
            String title = endpoint.macName + "  (Wi-Fi)";
            String sub = endpoint.host + ":" + endpoint.port;
            discoveredMacs.put(key, new DiscoveredEntry(key, title, sub, endpoint, null));
            renderDiscoveredList();
        }));

        if (BleTransport.hasBlePermissions(this)) {
            transport.getBleTransport().startDiscovery(this, bleMac -> runOnUiThread(() -> {
                String key = "ble:" + bleMac.device.getAddress();
                String title = bleMac.advertisedName + "  (Bluetooth)";
                String sub = "Tap to pair over Bluetooth LE";
                discoveredMacs.put(key, new DiscoveredEntry(key, title, sub, null, bleMac.device));
                renderDiscoveredList();
            }));
        }
    }

    private void stopScanning() {
        if (!scanning) return;
        scanning = false;
        btnScan.setText("Scan for Nearby Macs");
        transport.getLanTransport().stopDiscovery();
        transport.getBleTransport().stopDiscovery();
    }

    private void renderDiscoveredList() {
        discoveredContainer.removeAllViews();
        if (discoveredMacs.isEmpty()) {
            if (scanning) {
                TextView tv = new TextView(this);
                tv.setText("Searching Wi-Fi & Bluetooth for RingBar Macs…");
                tv.setPadding(8, 12, 8, 12);
                discoveredContainer.addView(tv);
            }
            return;
        }
        for (DiscoveredEntry entry : discoveredMacs.values()) {
            Button row = new Button(this);
            row.setAllCaps(false);
            row.setText(entry.displayTitle + "\n" + entry.subtitle);
            row.setOnClickListener(v -> {
                stopScanning();
                if (entry.lanEndpoint != null) {
                    beginLanPairing(entry.lanEndpoint.host, entry.lanEndpoint.port);
                } else if (entry.bleDevice != null) {
                    beginBlePairing(entry.bleDevice);
                }
            });
            discoveredContainer.addView(row);
        }
    }

    private void beginLanPairing(String host, int port) {
        showPairingProgress("Connecting to " + host + ":" + port + "…");
        transport.pairViaLan(host, port, makePairingCallback());
    }

    private void beginBlePairing(BluetoothDevice device) {
        showPairingProgress("Connecting via Bluetooth LE…");
        transport.pairViaBle(device, makePairingCallback());
    }

    private void showPairingProgress(String message) {
        sasBox.setVisibility(View.VISIBLE);
        txtSasTitle.setText("Pairing");
        txtSasCode.setText("…");
        txtSasHint.setText(message);
    }

    private LanTransport.PairingCallback makePairingCallback() {
        return new LanTransport.PairingCallback() {
            @Override
            public void onSasReady(String sasCode, String formattedSas, String macName) {
                runOnUiThread(() -> {
                    sasBox.setVisibility(View.VISIBLE);
                    txtSasTitle.setText("Confirm Code on " + macName);
                    txtSasCode.setText(formattedSas);
                    txtSasHint.setText("Verify this 6-digit code matches your Mac, then click Approve on Mac.");
                });
            }

            @Override
            public void onCompleted(boolean approved, String macId, String macName,
                                    byte[] encKey, byte[] macKey, String error) {
                runOnUiThread(() -> {
                    sasBox.setVisibility(View.GONE);
                    if (approved) {
                        Toast.makeText(MainActivity.this, "Paired with " + macName + "!", Toast.LENGTH_LONG).show();
                        refreshUi();
                        requestTileRefresh();
                    } else {
                        Toast.makeText(MainActivity.this,
                                "Pairing failed: " + (error != null ? error : "unknown error"),
                                Toast.LENGTH_LONG).show();
                    }
                });
            }
        };
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        refreshPermissions();
    }

    private void requestTileRefresh() {
        try {
            TileService.requestListeningState(this, new ComponentName(this, RingBarTileService.class));
        } catch (Exception ignored) {
        }
    }

    private static String relativeTime(long tsMs) {
        long sec = Math.max(0L, (System.currentTimeMillis() - tsMs) / 1000L);
        if (sec < 15) return "just now";
        if (sec < 60) return sec + "s ago";
        if (sec < 3600) return (sec / 60) + "m ago";
        return (sec / 3600) + "h ago";
    }
}
