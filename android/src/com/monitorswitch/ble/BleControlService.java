package com.monitorswitch.ble;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertisingSet;
import android.bluetooth.le.AdvertisingSetCallback;
import android.bluetooth.le.AdvertisingSetParameters;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.ParcelUuid;
import android.os.SystemClock;
import android.util.Log;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.UUID;

public final class BleControlService extends Service {
    private static final String TAG = "MonitorSwitchBLE";
    private static final String CHANNEL = "ble_control";
    private static final UUID SERVICE = UUID.fromString("7E3A0001-9B4C-4F12-A8D5-6C1E2B3A4D00");
    private static final UUID COMMAND = UUID.fromString("7E3A0002-9B4C-4F12-A8D5-6C1E2B3A4D00");
    private static final UUID RESPONSE = UUID.fromString("7E3A0003-9B4C-4F12-A8D5-6C1E2B3A4D00");
    private static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private static final int MAX_COMMAND_BYTES = 119;
    private static final int MAX_PENDING_REPLIES = 64;
    private static final long START_TIMEOUT_MS = 8_000;
    private static final long JAR_RETRY_MS = 60_000;
    private static final AdvertiseData SERVICE_DATA = new AdvertiseData.Builder()
            .addServiceUuid(new ParcelUuid(SERVICE)).build();
    private static final byte[] UNAUTHORIZED = reply("AUTH", "unauthorized", null);

    static volatile String status = "未运行";
    private volatile boolean destroyed;
    private boolean foreground;
    private HandlerThread thread;
    private Handler worker;
    private BluetoothManager bluetooth;
    private MonitorController monitor;
    private boolean jarsReady;
    private long jarsAttemptAt;
    private byte[] token;
    private BluetoothGattServer gatt;
    private GattEvents gattEvents;
    private BluetoothGattCharacteristic response;
    private boolean serviceReady;
    private BluetoothLeAdvertiser advertiser;
    private AdvertisingEvents advertisingEvents;
    private AdvertisingSet advertisingSet;

    private final Map<BluetoothDevice, Session> sessions = new HashMap<>();
    private final ArrayDeque<Reply> replies = new ArrayDeque<>();
    private boolean notifying;

    private static final class Session {
        final BluetoothDevice device;
        final ByteArrayOutputStream input = new ByteArrayOutputStream(MAX_COMMAND_BYTES);
        int mtu = 23;
        boolean authorized;
        boolean subscribed;
        byte[] lastReply = UNAUTHORIZED;

        Session(BluetoothDevice device) {
            this.device = device;
        }
    }

    private static final class Reply {
        final Session session;
        final byte[] bytes;
        final Runnable timeout;
        int sent;
        int retries;

        Reply(Session session, byte[] bytes, Runnable timeout) {
            this.session = session;
            this.bytes = bytes;
            this.timeout = timeout;
        }
    }

    static boolean hasBluetoothPermissions(Context context) {
        return context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
                && context.checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED;
    }

    static void requestCheck(Context context) {
        if (!hasBluetoothPermissions(context)) {
            status = "缺少蓝牙权限";
            return;
        }
        try {
            context.startForegroundService(new Intent(context, BleControlService.class));
        } catch (IllegalStateException | SecurityException error) {
            Log.w(TAG, "Android 未允许启动蓝牙前台服务", error);
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        bluetooth = getSystemService(BluetoothManager.class);
        monitor = new MonitorController(this);
        thread = new HandlerThread("MonitorSwitch BLE");
        thread.start();
        worker = new Handler(thread.getLooper());

        IntentFilter wake = new IntentFilter(Intent.ACTION_SCREEN_ON);
        wake.addAction(Intent.ACTION_USER_PRESENT);
        wake.addAction(Intent.ACTION_DREAMING_STOPPED);
        wake.addAction("android.intent.action.DOCK_IDLE_EXIT");
        wake.addAction(BluetoothAdapter.ACTION_STATE_CHANGED);
        registerReceiver(wakeReceiver, wake, Context.RECEIVER_EXPORTED);
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (!hasBluetoothPermissions(this)) {
            status = "缺少蓝牙权限";
            stopSelf();
            return START_NOT_STICKY;
        }
        if (!foreground) {
            NotificationManager notifications = getSystemService(NotificationManager.class);
            notifications.createNotificationChannel(new NotificationChannel(
                    CHANNEL, "MonitorSwitch BLE", NotificationManager.IMPORTANCE_LOW));
            Notification notification = new Notification.Builder(this, CHANNEL)
                    .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
                    .setContentTitle("MonitorSwitch BLE")
                    .setContentText("显示器蓝牙控制服务")
                    .setOngoing(true)
                    .build();
            try {
                startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE);
            } catch (SecurityException | IllegalStateException error) {
                status = "蓝牙前台服务无法启动";
                stopSelf();
                return START_NOT_STICKY;
            }
            foreground = true;
            BootReceiver.scheduleCheck(this);
        }
        worker.post(() -> checkHealth(true));
        return START_STICKY;
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onDestroy() {
        destroyed = true;
        unregisterReceiver(wakeReceiver);
        worker.post(() -> {
            closeGatt();
            worker.removeCallbacksAndMessages(null);
            if (foreground) status = "未运行";
            thread.quitSafely();
        });
        super.onDestroy();
    }

    private final class WakeReceiver extends BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (foreground) worker.post(() -> checkHealth(true));
        }
    }

    private final WakeReceiver wakeReceiver = new WakeReceiver();

    /** worker 线程初始化：一次性部署内置 JAR（失败时按分钟重试），并在启动/唤醒时写入待机保护位。 */
    private void prepareMonitor() {
        long now = SystemClock.elapsedRealtime();
        if (!jarsReady && (jarsAttemptAt == 0 || now - jarsAttemptAt >= JAR_RETRY_MS)) {
            jarsAttemptAt = now;
            try {
                jarsReady = monitor.predeployJars();
            } catch (RuntimeException error) {
                jarsReady = false;
                Log.w(TAG, "预部署内置工具失败", error);
            }
            if (!jarsReady) Log.w(TAG, "内置 MtkDirectTool/VolDirectTool 部署失败，硬件直写可能不可用");
        }
        monitor.ensureStandbyProtection();
    }

    private void checkHealth(boolean probeAdvertising) {
        if (destroyed) return;
        prepareMonitor();
        try {
            byte[] updated = MainActivity.token(this).getBytes(StandardCharsets.UTF_8);
            if (!Arrays.equals(token, updated)) {
                token = updated;
                if (!sessions.isEmpty()) closeGatt();
            }
            BluetoothAdapter adapter = bluetooth.getAdapter();
            if (adapter == null || !adapter.isEnabled()) {
                closeGatt();
                status = adapter == null ? "蓝牙不可用" : "蓝牙已关闭";
                return;
            }
            if (serviceReady && gatt.getService(SERVICE) == null) closeGatt();
            if (gatt == null) {
                openGatt();
            } else if (serviceReady && advertisingEvents == null) {
                startAdvertising(adapter);
            } else if (probeAdvertising && advertisingSet != null) {
                advertisingEvents.probe();
            }
        } catch (IllegalStateException | SecurityException error) {
            closeGatt();
            status = "蓝牙不可用";
            Log.w(TAG, "BLE 检查失败", error);
        }
    }

    private void openGatt() {
        status = "正在启动 GATT";
        GattEvents events = new GattEvents();
        gattEvents = events;
        gatt = bluetooth.openGattServer(this, events);
        if (gatt == null) {
            handleGattFailure();
            return;
        }
        BluetoothGattService service = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
        service.addCharacteristic(new BluetoothGattCharacteristic(COMMAND,
                BluetoothGattCharacteristic.PROPERTY_WRITE | BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
                BluetoothGattCharacteristic.PERMISSION_WRITE));
        response = new BluetoothGattCharacteristic(RESPONSE,
                BluetoothGattCharacteristic.PROPERTY_READ | BluetoothGattCharacteristic.PROPERTY_NOTIFY,
                BluetoothGattCharacteristic.PERMISSION_READ);
        response.addDescriptor(new BluetoothGattDescriptor(CCCD,
                BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE));
        service.addCharacteristic(response);
        if (!gatt.addService(service)) {
            handleGattFailure();
            return;
        }
        worker.postDelayed(() -> {
            if (gattEvents == events && !serviceReady) handleGattFailure();
        }, START_TIMEOUT_MS);
    }

    private void handleGattFailure() {
        closeGatt();
        status = "GATT 启动失败";
    }

    private void startAdvertising(BluetoothAdapter adapter) {
        advertiser = adapter.getBluetoothLeAdvertiser();
        if (advertiser == null) {
            status = "BLE 广播不可用";
            return;
        }
        status = "正在启动广播";
        AdvertisingEvents events = new AdvertisingEvents();
        advertisingEvents = events;
        AdvertisingSetParameters parameters = new AdvertisingSetParameters.Builder()
                .setLegacyMode(true)
                .setConnectable(true)
                .setScannable(true)
                .setInterval(AdvertisingSetParameters.INTERVAL_MEDIUM)
                .build();
        advertiser.startAdvertisingSet(parameters, SERVICE_DATA, null, null, null, 0, 0, events, worker);
        worker.postDelayed(() -> {
            if (advertisingEvents == events && advertisingSet == null) advertisingLost("BLE 广播启动超时");
        }, START_TIMEOUT_MS);
    }

    private void advertisingLost(String message) {
        stopAdvertising();
        status = message;
    }

    private void stopAdvertising() {
        AdvertisingEvents previous = advertisingEvents;
        advertisingEvents = null;
        advertisingSet = null;
        BluetoothLeAdvertiser previousAdvertiser = advertiser;
        advertiser = null;
        if (previous != null) {
            try {
                previousAdvertiser.stopAdvertisingSet(previous);
            } catch (IllegalStateException | SecurityException ignored) {}
        }
    }

    private void closeGatt() {
        stopAdvertising();
        BluetoothGattServer previous = gatt;
        gatt = null;
        gattEvents = null;
        response = null;
        serviceReady = false;
        sessions.clear();
        replies.clear();
        notifying = false;
        if (previous != null) {
            try {
                previous.close();
            } catch (IllegalStateException | SecurityException ignored) {}
        }
    }

    private final class AdvertisingEvents extends AdvertisingSetCallback {
        private boolean awaitingDataResult;
        private long lastProbe;

        void probe() {
            long now = SystemClock.elapsedRealtime();
            if (awaitingDataResult || (lastProbe != 0 && now - lastProbe < 5_000)) return;
            lastProbe = now;
            awaitingDataResult = true;
            // Confirm the controller still accepts updates without stopping an active advertisement.
            advertisingSet.setAdvertisingData(SERVICE_DATA);
            worker.postDelayed(() -> {
                if (advertisingEvents == this && awaitingDataResult && lastProbe == now) recoverAdvertising();
            }, START_TIMEOUT_MS);
        }

        private void recoverAdvertising() {
            advertisingLost("BLE 广播检查失败");
            checkHealth(false);
        }

        @Override
        public void onAdvertisingSetStarted(AdvertisingSet set, int txPower, int result) {
            if (advertisingEvents != this || destroyed) return;
            if (result == ADVERTISE_SUCCESS && set != null) {
                advertisingSet = set;
                status = "蓝牙广播运行中";
            } else {
                advertisingLost("BLE 广播启动失败 (" + result + ")");
            }
        }

        @Override
        public void onAdvertisingDataSet(AdvertisingSet set, int result) {
            if (advertisingEvents != this || !awaitingDataResult || destroyed) return;
            awaitingDataResult = false;
            if (result != ADVERTISE_SUCCESS) recoverAdvertising();
        }

        @Override
        public void onAdvertisingEnabled(AdvertisingSet set, boolean enable, int result) {
            if (advertisingEvents == this && (!enable || result != ADVERTISE_SUCCESS)) {
                advertisingLost("BLE 广播已停止");
            }
        }

        @Override
        public void onAdvertisingSetStopped(AdvertisingSet set) {
            if (advertisingEvents == this) advertisingLost("BLE 广播已停止");
        }
    }

    private final class GattEvents extends BluetoothGattServerCallback {
        private void dispatch(Runnable action) {
            worker.post(() -> {
                if (gattEvents != this || destroyed) return;
                try {
                    action.run();
                } catch (IllegalStateException | SecurityException error) {
                    handleGattFailure();
                    Log.w(TAG, "GATT 不可用", error);
                }
            });
        }

        @Override
        public void onServiceAdded(int result, BluetoothGattService service) {
            dispatch(() -> {
                if (!SERVICE.equals(service.getUuid()) || result != BluetoothGatt.GATT_SUCCESS) {
                    handleGattFailure();
                    return;
                }
                // The platform returns the registered characteristics with their ATT instance IDs.
                response = service.getCharacteristic(RESPONSE);
                serviceReady = response != null;
                checkHealth(false);
            });
        }

        @Override
        public void onConnectionStateChange(BluetoothDevice device, int result, int state) {
            dispatch(() -> {
                if (result == BluetoothGatt.GATT_SUCCESS && state == BluetoothProfile.STATE_CONNECTED) {
                    sessions.putIfAbsent(device, new Session(device));
                    if (advertisingEvents == null) checkHealth(false);
                } else if (state == BluetoothProfile.STATE_DISCONNECTED || result != BluetoothGatt.GATT_SUCCESS) {
                    removeSession(device);
                    if (advertisingEvents == null) checkHealth(false);
                }
            });
        }

        @Override
        public void onMtuChanged(BluetoothDevice device, int mtu) {
            dispatch(() -> {
                Session session = sessions.get(device);
                if (session != null) session.mtu = Math.max(23, mtu);
            });
        }

        @Override
        public void onCharacteristicReadRequest(BluetoothDevice device, int id, int offset,
                                                BluetoothGattCharacteristic characteristic) {
            dispatch(() -> {
                Session session = sessions.get(device);
                if (!RESPONSE.equals(characteristic.getUuid()) || session == null) {
                    gatt.sendResponse(device, id, BluetoothGatt.GATT_READ_NOT_PERMITTED, offset, null);
                    return;
                }
                respondToRead(session, id, offset, session.authorized ? session.lastReply : UNAUTHORIZED);
            });
        }

        @Override
        public void onCharacteristicWriteRequest(BluetoothDevice device, int id,
                BluetoothGattCharacteristic characteristic, boolean prepared, boolean needsResponse,
                int offset, byte[] value) {
            byte[] bytes = value.clone();
            dispatch(() -> {
                Session session = sessions.get(device);
                if (!COMMAND.equals(characteristic.getUuid()) || session == null) {
                    sendWriteResult(device, id, needsResponse, BluetoothGatt.GATT_WRITE_NOT_PERMITTED);
                } else {
                    acceptCommand(session, bytes, id, prepared, needsResponse, offset);
                }
            });
        }

        @Override
        public void onDescriptorReadRequest(BluetoothDevice device, int id, int offset, BluetoothGattDescriptor descriptor) {
            dispatch(() -> {
                Session session = sessions.get(device);
                if (!isResponseCCCD(descriptor) || session == null) {
                    gatt.sendResponse(device, id, BluetoothGatt.GATT_READ_NOT_PERMITTED, offset, null);
                    return;
                }
                respondToRead(session, id, offset, session.subscribed
                        ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE);
            });
        }

        @Override
        public void onDescriptorWriteRequest(BluetoothDevice device, int id, BluetoothGattDescriptor descriptor,
                boolean prepared, boolean needsResponse, int offset, byte[] value) {
            byte[] bytes = value.clone();
            dispatch(() -> {
                Session session = sessions.get(device);
                int result = BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED;
                if (session != null && isResponseCCCD(descriptor) && !prepared && offset == 0) {
                    if (Arrays.equals(bytes, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)) {
                        session.subscribed = true;
                        result = BluetoothGatt.GATT_SUCCESS;
                    } else if (Arrays.equals(bytes, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE)) {
                        session.subscribed = false;
                        result = BluetoothGatt.GATT_SUCCESS;
                    }
                }
                sendWriteResult(device, id, needsResponse, result);
            });
        }

        @Override
        public void onExecuteWrite(BluetoothDevice device, int id, boolean execute) {
            dispatch(() -> sendWriteResult(device, id, true, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED));
        }

        @Override
        public void onNotificationSent(BluetoothDevice device, int result) {
            dispatch(() -> {
                Reply current = replies.peek();
                if (!notifying || current == null || !current.session.device.equals(device)) return;
                worker.removeCallbacks(current.timeout);
                notifying = false;
                if (result != BluetoothGatt.GATT_SUCCESS) {
                    disconnect(current.session);
                } else {
                    if (current.sent == current.bytes.length) replies.remove();
                    sendNextNotification();
                }
            });
        }
    }

    private static boolean isResponseCCCD(BluetoothGattDescriptor descriptor) {
        return CCCD.equals(descriptor.getUuid()) && RESPONSE.equals(descriptor.getCharacteristic().getUuid());
    }

    private void respondToRead(Session session, int id, int offset, byte[] value) {
        if (offset < 0 || offset > value.length) {
            gatt.sendResponse(session.device, id, BluetoothGatt.GATT_INVALID_OFFSET, offset, null);
            return;
        }
        byte[] chunk = Arrays.copyOfRange(value, offset, Math.min(value.length, offset + session.mtu - 1));
        gatt.sendResponse(session.device, id, BluetoothGatt.GATT_SUCCESS, offset, chunk);
    }

    private void sendWriteResult(BluetoothDevice device, int id, boolean needsResponse, int result) {
        if (needsResponse) gatt.sendResponse(device, id, result, 0, null);
    }

    private void acceptCommand(Session session, byte[] bytes, int id, boolean prepared, boolean needsResponse, int offset) {
        if (prepared || offset != 0) {
            sendWriteResult(session.device, id, needsResponse, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED);
            return;
        }
        boolean complete = bytes.length > 0 && bytes[bytes.length - 1] == '\n';
        int count = bytes.length - (complete ? 1 : 0);
        if (session.input.size() + count >= MAX_COMMAND_BYTES || count == 0 && !complete) {
            session.input.reset();
            sendWriteResult(session.device, id, needsResponse, BluetoothGatt.GATT_INVALID_ATTRIBUTE_LENGTH);
            return;
        }
        for (int i = 0; i < count; i++) {
            int value = bytes[i] & 0xff;
            if (value < 32 || value == 127) {
                session.input.reset();
                sendWriteResult(session.device, id, needsResponse, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED);
                return;
            }
        }
        session.input.write(bytes, 0, count);
        sendWriteResult(session.device, id, needsResponse, BluetoothGatt.GATT_SUCCESS);
        if (complete) {
            byte[] line = session.input.toByteArray();
            session.input.reset();
            enqueueReply(session, execute(session, line));
        }
    }

    private byte[] execute(Session session, byte[] line) {
        int split = 0;
        while (split < line.length && line[split] != ' ') split++;
        String command = new String(line, 0, split, StandardCharsets.UTF_8);
        boolean hasArgument = split < line.length;
        byte[] argument = hasArgument ? Arrays.copyOfRange(line, split + 1, line.length) : new byte[0];
        if ("AUTH".equals(command)) {
            session.authorized = MessageDigest.isEqual(token, argument);
            return reply(command, session.authorized ? null : "unauthorized", null);
        }
        if (!session.authorized) return reply(command, "unauthorized", null);

        JSONObject state = new JSONObject();
        String error;
        try {
            switch (command) {
                case "PING":
                    error = hasArgument ? "invalid_argument" : null;
                    break;
                case "STATE":
                    error = hasArgument ? "invalid_argument" : null;
                    if (error == null) monitor.addState(state);
                    break;
                case "SOURCE":
                    int source = integer(argument);
                    error = MonitorController.isSource(source) ? monitor.switchSource(source) : "invalid_argument";
                    monitor.addSource(state);
                    break;
                case "VOLUME":
                    int volume = integer(argument);
                    error = volume >= 0 && volume <= 100 ? monitor.setVolume(volume) : "invalid_argument";
                    monitor.addAudio(state);
                    break;
                case "MUTE":
                    error = hasArgument ? "invalid_argument" : monitor.toggleMute();
                    monitor.addAudio(state);
                    break;
                case "BACKLIGHT":
                    int level = integer(argument);
                    if (level >= 1 && level <= 100) {
                        error = monitor.setBacklight(level);
                        if (error == null) state.put("backlight", level);
                    } else {
                        error = "invalid_argument";
                    }
                    break;
                default:
                    error = "unknown_command";
            }
        } catch (JSONException | RuntimeException failure) {
            Log.w(TAG, "无法完成蓝牙指令", failure);
            error = "unavailable";
        }
        return reply(command, error, state);
    }

    private static int integer(byte[] bytes) {
        if (bytes.length == 0 || bytes.length > 3) return -1;
        int result = 0;
        for (byte digit : bytes) {
            if (digit < '0' || digit > '9') return -1;
            result = result * 10 + digit - '0';
        }
        return result;
    }

    private static byte[] reply(String command, String error, JSONObject state) {
        JSONObject result = state == null ? new JSONObject() : state;
        try {
            result.put("ok", error == null);
            result.put("cmd", command);
            if (error != null) result.put("err", error);
        } catch (JSONException impossible) {
            throw new IllegalStateException(impossible);
        }
        return (result.toString() + "\n").getBytes(StandardCharsets.UTF_8);
    }

    private void enqueueReply(Session session, byte[] bytes) {
        session.lastReply = bytes;
        if (!session.subscribed) return;
        if (replies.size() >= MAX_PENDING_REPLIES) {
            disconnect(session);
            return;
        }
        replies.add(new Reply(session, bytes, () -> disconnect(session)));
        sendNextNotification();
    }

    private void sendNextNotification() {
        if (notifying || gatt == null) return;
        Reply current;
        while ((current = replies.peek()) != null) {
            Session session = current.session;
            if (sessions.get(session.device) != session || !session.subscribed) {
                replies.remove();
                continue;
            }
            int end = Math.min(current.bytes.length, current.sent + session.mtu - 3);
            byte[] packet = Arrays.copyOfRange(current.bytes, current.sent, end);
            int result = gatt.notifyCharacteristicChanged(session.device, response, false, packet);
            if (result == BluetoothStatusCodes.SUCCESS) {
                current.sent = end;
                current.retries = 0;
                notifying = true;
                worker.postDelayed(current.timeout, 2_000);
            } else if (++current.retries <= 3) {
                worker.postDelayed(this::sendNextNotification, 75);
            } else {
                disconnect(session);
            }
            return;
        }
    }

    private void removeSession(BluetoothDevice device) {
        Session removed = sessions.remove(device);
        Reply current = replies.peek();
        if (current != null && current.session == removed) {
            worker.removeCallbacks(current.timeout);
            notifying = false;
        }
        replies.removeIf(reply -> reply.session == removed);
        sendNextNotification();
    }

    private void disconnect(Session session) {
        if (sessions.get(session.device) != session) return;
        gatt.cancelConnection(session.device);
        removeSession(session.device);
    }
}
