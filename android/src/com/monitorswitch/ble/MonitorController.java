package com.monitorswitch.ble;

import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.media.AudioManager;
import android.os.SystemClock;
import android.provider.Settings;
import android.util.Log;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/**
 * 显示器本机控制执行器：与 macOS 端 AppState.swift / Device.swift 的设备命令完全一致。
 *
 * 所有方法都只在 BleControlService 的 worker 线程调用，因此这里的字段无需加锁；
 * 任何耗时操作（资产释放、Binder transact、轮询等待）都不会碰主线程。
 */
final class MonitorController {
    private static final String TAG = "MonitorSwitchBLE";
    private static final int MUSIC = AudioManager.STREAM_MUSIC;
    private static final String LAST_SOURCE = "mitv.tvplayer.hdmi.last.source";
    private static final String TV_PLAYER = "com.xiaomi.mitv.tvplayer";
    private static final String CACHE_DIR = "/data/data/mitv.service/cache";
    private static final String MTK_JAR = CACHE_DIR + "/MtkDirectTool.jar";
    private static final String VOL_JAR = CACHE_DIR + "/VolDirectTool.jar";
    private static final String MTK_ASSET = "MtkDirectTool.jar";
    private static final String VOL_ASSET = "VolDirectTool.jar";
    private static final String PIC_MODE_ACTION = "com.xiaomi.mitv.action.PIC_MODE_CHANGED";
    private static final String BACKLIGHT_KEY = "g_disp__disp_back_light";
    private static final String STANDBY_MASK = "persist.appcontrol_w_mask";
    private static final String STANDBY_MASK_VALUE = "-134250497";
    private static final long STANDBY_INTERVAL_MS = 10 * 60_000L;
    private static final int SOURCE_POLL_MS = 100;
    private static final int SOURCE_REUSE_WAIT_MS = 1500;
    private static final int SOURCE_TVSERVICE_WAIT_MS = 900;
    private static final int SOURCE_ACTIVITY_WAIT_MS = 2400;
    private static final int SOURCE_CONFIRMATION_BUDGET_MS = 4400;

    private final Context context;
    private final AudioManager audio;
    private boolean mtkDeployed;
    private boolean volDeployed;
    private long standbyAt;

    MonitorController(Context context) {
        this.context = context;
        audio = context.getSystemService(AudioManager.class);
    }

    // MARK: 内置工具部署

    /** 从 APK assets 释放两个 JAR，并经 TvService 拷进 mitv.service 私有目录；成功一次后不再重复。 */
    boolean predeployJars() {
        boolean mtk = ensureMtkJar();
        boolean vol = ensureVolJar();
        if (!mtk || !vol) Log.w(TAG, "内置工具部署未全部成功：Mtk=" + mtk + " Vol=" + vol);
        return mtk && vol;
    }

    private boolean ensureMtkJar() {
        if (mtkDeployed) return true;
        mtkDeployed = deployJar(MTK_ASSET, MTK_JAR);
        return mtkDeployed;
    }

    private boolean ensureVolJar() {
        if (volDeployed) return true;
        volDeployed = deployJar(VOL_ASSET, VOL_JAR);
        return volDeployed;
    }

    private boolean deployJar(String asset, String remotePath) {
        if (!TvServiceBridge.isAvailable()) return false;
        File staged = stageAsset(asset);
        if (staged == null) return false;
        boolean copied = TvServiceBridge.runArgs("cp", staged.getAbsolutePath(), remotePath);
        if (!copied) Log.w(TAG, "无法部署 " + asset + " 到 " + remotePath);
        return copied;
    }

    private File stageAsset(String asset) {
        try {
            File dir = context.getExternalCacheDir();
            if (dir == null) dir = context.getCacheDir();
            File target = new File(dir, asset);
            try (InputStream input = context.getAssets().open(asset);
                 OutputStream output = new FileOutputStream(target)) {
                byte[] buffer = new byte[8 * 1024];
                int read;
                while ((read = input.read(buffer)) != -1) output.write(buffer, 0, read);
            }
            // cp 由 mitv.service 以特权身份执行，尽量放开其它用户的读权限。
            if (!target.setReadable(true, false)) Log.w(TAG, "无法设置 " + asset + " 的读权限");
            return target;
        } catch (IOException | RuntimeException error) {
            // 直接启动（用户未解锁）阶段外部缓存可能不可用，交给 prepareMonitor 稍后重试。
            Log.w(TAG, "无法释放内置资产 " + asset, error);
            return null;
        }
    }

    // MARK: 小米电视待机保护位

    /** 幂等节流：服务启动与每次亮屏/唤醒检查时最多每 10 分钟写一次。 */
    void ensureStandbyProtection() {
        long now = SystemClock.elapsedRealtime();
        if (standbyAt != 0 && now - standbyAt < STANDBY_INTERVAL_MS) return;
        standbyAt = now;
        if (!TvServiceBridge.runArgs("setprop", STANDBY_MASK, STANDBY_MASK_VALUE)) {
            Log.w(TAG, "待机保护位 " + STANDBY_MASK + " 写入失败");
        }
    }

    // MARK: 切源

    // Bound all attempts by a shared deadline so the BLE client still receives a reply.
    String switchSource(int id) {
        if (!isSource(id)) return "invalid_argument";
        if (setting(LAST_SOURCE) == id) return null;
        long deadline = SystemClock.elapsedRealtime() + SOURCE_CONFIRMATION_BUDGET_MS;
        // The system player is singleTask: normally it handles the new input in onNewIntent.
        // Avoid rebuilding its task while the current input is still visible.
        boolean activitySubmitted = launchSourceActivity(id, false);
        if (activitySubmitted && waitForSource(id, SOURCE_REUSE_WAIT_MS, deadline)) {
            Log.i(TAG, "信号源已切换（复用播放器）：" + id);
            return null;
        }
        if (setting(LAST_SOURCE) == id) return null;
        Log.i(TAG, "复用播放器未确认切换，尝试兼容路径：" + id);
        boolean submitted = launchSourceThroughTvService(id);
        if (submitted && waitForSource(id, SOURCE_TVSERVICE_WAIT_MS, deadline)) return null;
        // Some firmware acknowledges the Binder transaction without starting the player.
        // Rebuild the player's task only if neither earlier attempt applied the input.
        if (setting(LAST_SOURCE) == id) return null;
        if (SystemClock.elapsedRealtime() < deadline && launchSourceActivity(id, true)) {
            return waitForSource(id, SOURCE_ACTIVITY_WAIT_MS, deadline) ? null : "not_applied";
        }
        return activitySubmitted || submitted ? "not_applied" : "unsupported";
    }

    private boolean waitForSource(int id, int timeoutMs, long commandDeadline) {
        long deadline = Math.min(commandDeadline, SystemClock.elapsedRealtime() + timeoutMs);
        while (true) {
            if (setting(LAST_SOURCE) == id) return true;
            long remaining = deadline - SystemClock.elapsedRealtime();
            if (remaining <= 0) return false;
            SystemClock.sleep(Math.min(remaining, SOURCE_POLL_MS));
        }
    }

    private boolean launchSourceThroughTvService(int id) {
        if (!TvServiceBridge.isAvailable()) return false;
        TvServiceBridge.runArgs("am", "force-stop", TV_PLAYER);
        return TvServiceBridge.runArgs("am", "start",
                "-a", TV_PLAYER + ".EXTSRC_PLAY",
                "-n", TV_PLAYER + "/.ExternalSourceActivity",
                "--ei", "input", Integer.toString(id),
                "-f", "0x10000000");
    }

    private boolean launchSourceActivity(int id, boolean rebuildTask) {
        Intent intent = new Intent(TV_PLAYER + ".EXTSRC_PLAY")
                .setClassName(TV_PLAYER, TV_PLAYER + ".ExternalSourceActivity")
                .putExtra("input", id)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        if (rebuildTask) intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK);
        try {
            context.startActivity(intent);
            return true;
        } catch (ActivityNotFoundException | SecurityException error) {
            Log.w(TAG, "无法拉起切源 Activity", error);
            return false;
        }
    }

    // MARK: 背光（寄存器直写，与 AppState.swift 同款三步：寄存器 → 广播 → 记账）

    String setBacklight(int level) {
        int value = Math.max(1, Math.min(100, level)); // 下限 1：0 可能黑屏
        if (!TvServiceBridge.isAvailable()) return "unsupported";
        if (!ensureMtkJar()) return "unavailable";
        boolean written = TvServiceBridge.runArgs(
                "CLASSPATH=" + MTK_JAR, "/system/bin/app_process", CACHE_DIR,
                "MtkDirectTool", "set", BACKLIGHT_KEY, Integer.toString(value), "3");
        if (!written) return "unavailable";
        refreshPictureMode();
        writeBacklightSettings(value);
        return null;
    }

    private void refreshPictureMode() {
        // 与 ADB 通道完全一致的 am broadcast（已验证生效）；TvService 不可用时退回本进程广播。
        if (TvServiceBridge.runArgs("am", "broadcast", "-a", PIC_MODE_ACTION, "--ei", "picmode", "7")) return;
        try {
            context.sendBroadcast(new Intent(PIC_MODE_ACTION).putExtra("picmode", 7));
        } catch (RuntimeException error) {
            Log.w(TAG, "画质刷新广播失败", error);
        }
    }

    private void writeBacklightSettings(int value) {
        boolean saved = putGlobal("picture_backlight", value) & putGlobal("xiaomi_picture_backlight", value);
        if (saved) return;
        Log.w(TAG, "Settings.Global 背光记账失败，改经 TvService 兜底");
        boolean first = TvServiceBridge.runArgs("settings", "put", "global", "picture_backlight", Integer.toString(value));
        boolean second = TvServiceBridge.runArgs("settings", "put", "global", "xiaomi_picture_backlight", Integer.toString(value));
        if (!first || !second) Log.w(TAG, "背光记账兜底同样失败");
    }

    private boolean putGlobal(String key, int value) {
        try {
            return Settings.Global.putInt(context.getContentResolver(), key, value);
        } catch (RuntimeException error) {
            Log.w(TAG, "写入 Settings.Global 失败：" + key, error);
            return false;
        }
    }

    // MARK: 音量与静音

    String setVolume(int percent) {
        int max = audio.getStreamMaxVolume(MUSIC);
        if (max <= 0) return "unsupported";
        int target = Math.round(percent * max / 100f);
        audio.setStreamVolume(MUSIC, target, AudioManager.FLAG_SHOW_UI);
        if (target > 0 && audio.isStreamMute(MUSIC)) {
            audio.adjustStreamVolume(MUSIC, AudioManager.ADJUST_UNMUTE, AudioManager.FLAG_SHOW_UI);
        }
        if (audio.getStreamVolume(MUSIC) == target) return null;
        SystemClock.sleep(100);
        if (audio.getStreamVolume(MUSIC) == target) return null;
        // 本机写入未生效：回退 VolDirectTool（与小爱同学同一条生效路径）。
        if (!ensureVolJar()) return "not_applied";
        boolean invoked = TvServiceBridge.runArgs(
                "CLASSPATH=" + VOL_JAR, "/system/bin/app_process", CACHE_DIR,
                "VolDirectTool", "set", "3", Integer.toString(target));
        if (!invoked) return "not_applied";
        SystemClock.sleep(100);
        return audio.getStreamVolume(MUSIC) == target ? null : "not_applied";
    }

    String toggleMute() {
        boolean before = audio.isStreamMute(MUSIC);
        audio.adjustStreamVolume(MUSIC, AudioManager.ADJUST_TOGGLE_MUTE, AudioManager.FLAG_SHOW_UI);
        if (audio.isStreamMute(MUSIC) != before) return null;
        SystemClock.sleep(100);
        if (audio.isStreamMute(MUSIC) != before) return null;
        // 仍无变化：回退系统 keyevent（与 AppState.swift 一致）。
        if (!TvServiceBridge.runArgs("input", "keyevent", "KEYCODE_VOLUME_MUTE")) return "not_applied";
        SystemClock.sleep(100);
        return audio.isStreamMute(MUSIC) != before ? null : "not_applied";
    }

    // MARK: 状态

    void addState(JSONObject body) throws JSONException {
        addSource(body);
        // The remote, picture mode changes and the ADB client can update the level
        // while this service is running, so read the current setting for every STATE.
        int value = setting("picture_backlight");
        if (value < 1 || value > 100) value = setting("xiaomi_picture_backlight");
        if (value >= 1 && value <= 100) body.put("backlight", value);
        addAudio(body);
    }

    void addSource(JSONObject body) throws JSONException {
        int source = setting(LAST_SOURCE);
        if (isSource(source)) body.put("source", source);
    }

    void addAudio(JSONObject body) throws JSONException {
        int max = audio.getStreamMaxVolume(MUSIC);
        if (max > 0) {
            int volume = Math.round(100f * audio.getStreamVolume(MUSIC) / max);
            body.put("volume", Math.min(100, Math.max(0, volume)));
            body.put("volumeMax", 100);
        }
        body.put("muted", audio.isStreamMute(MUSIC));
    }

    private int setting(String key) {
        return Settings.Global.getInt(context.getContentResolver(), key, -1);
    }

    static boolean isSource(int id) {
        return id == 23 || id == 24 || id == 29 || id == 30;
    }
}
