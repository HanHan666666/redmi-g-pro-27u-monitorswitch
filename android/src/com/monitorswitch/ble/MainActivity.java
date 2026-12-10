package com.monitorswitch.ble;

import android.Manifest;
import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.provider.Settings;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public final class MainActivity extends Activity {
    static final String SET_TOKEN = "com.monitorswitch.ble.ACTION_SET_TOKEN";
    private static final String DEFAULT_TOKEN = "MonitorSwitchBLE";
    private static final String TOKEN_KEY = "token";
    private static final int REQUEST_PERMISSIONS = 1001;
    private static final String[] RUNTIME_PERMISSIONS = {
            Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.POST_NOTIFICATIONS,
    };

    private final Handler ui = new Handler(Looper.getMainLooper());
    private TextView statusView;
    private Button grantButton;
    private boolean promptedPermissions;
    private final Runnable update = new Runnable() {
        @Override
        public void run() {
            refreshUi();
            ui.postDelayed(this, 1_000);
        }
    };

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);

        float density = getResources().getDisplayMetrics().density;
        int pad = Math.round(28 * density);
        int gap = Math.round(12 * density);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(pad, pad, pad, pad);
        root.setBackgroundColor(Color.parseColor("#14161A"));

        TextView title = new TextView(this);
        title.setText("MonitorSwitch BLE");
        title.setTextSize(26);
        title.setTextColor(Color.WHITE);
        root.addView(title);

        statusView = new TextView(this);
        statusView.setTextSize(18);
        statusView.setTextColor(Color.parseColor("#D8DEE9"));
        statusView.setPadding(0, gap, 0, gap * 2);
        root.addView(statusView);

        grantButton = makeButton("授权蓝牙与通知权限", gap, v -> requestMissingPermissions());
        root.addView(grantButton);

        root.addView(makeButton("打开无障碍设置（后台切源与待机保活）", gap, v -> openAccessibilitySettings()));
        root.addView(makeButton("打开电池优化设置（可选，防止杀后台）", gap, v -> openBatterySettings()));
        root.addView(makeButton("重新检测并启动蓝牙服务", gap, v -> {
            BleControlService.requestCheck(this);
            refreshUi();
        }));

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.addView(root);
        setContentView(scroll);
    }

    private Button makeButton(String label, int bottomGap, android.view.View.OnClickListener listener) {
        Button button = new Button(this);
        button.setText(label);
        button.setAllCaps(false);
        button.setTextSize(16);
        button.setFocusable(true);
        button.setFocusableInTouchMode(false);
        button.setOnClickListener(listener);
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        params.bottomMargin = bottomGap;
        button.setLayoutParams(params);
        return button;
    }

    @Override
    protected void onStart() {
        super.onStart();
        if (!BleControlService.hasBluetoothPermissions(this)) {
            if (!promptedPermissions) {
                promptedPermissions = true;
                requestMissingPermissions();
            }
        } else {
            BleControlService.requestCheck(this);
        }
        refreshUi();
        ui.post(update);
    }

    @Override
    protected void onStop() {
        ui.removeCallbacks(update);
        super.onStop();
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode != REQUEST_PERMISSIONS) return;
        if (BleControlService.hasBluetoothPermissions(this)) {
            BleControlService.requestCheck(this);
        } else {
            Toast.makeText(this, "请允许蓝牙权限以开启显示器蓝牙控制", Toast.LENGTH_LONG).show();
        }
        refreshUi();
    }

    private void requestMissingPermissions() {
        List<String> missing = new ArrayList<>();
        for (String permission : RUNTIME_PERMISSIONS) {
            if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
                missing.add(permission);
            }
        }
        if (missing.isEmpty()) {
            BleControlService.requestCheck(this);
            refreshUi();
            return;
        }
        requestPermissions(missing.toArray(new String[0]), REQUEST_PERMISSIONS);
    }

    private void openAccessibilitySettings() {
        if (!tryStartActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))) {
            Toast.makeText(this, "当前系统未提供无障碍设置入口，可选用 install-apk.sh 启用", Toast.LENGTH_LONG).show();
        }
    }

    private void openBatterySettings() {
        Intent direct = new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:" + getPackageName()));
        if (tryStartActivity(direct)) return;
        if (!tryStartActivity(new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))) {
            Toast.makeText(this, "当前系统未提供电池优化设置入口", Toast.LENGTH_LONG).show();
        }
    }

    private boolean tryStartActivity(Intent intent) {
        try {
            startActivity(intent);
            return true;
        } catch (RuntimeException error) {
            return false;
        }
    }

    private void refreshUi() {
        boolean btReady = BleControlService.hasBluetoothPermissions(this);
        boolean accEnabled = isAccessibilityEnabled();
        boolean batteryExempt = isBatteryOptimizationIgnored();
        grantButton.setVisibility(btReady ? android.view.View.GONE : android.view.View.VISIBLE);

        StringBuilder sb = new StringBuilder();
        sb.append("蓝牙服务：").append(BleControlService.status).append('\n');
        sb.append("配对 Token：").append(token(this)).append('\n');
        sb.append("蓝牙权限：").append(btReady ? "已授权" : "未授权（请点击下方按钮允许）").append('\n');
        sb.append("无障碍服务：").append(accEnabled ? "已开启" : "未开启（若后台切源失败，请开启）").append('\n');
        sb.append("电池优化：").append(batteryExempt ? "已忽略省电限制" : "默认（可选关闭）").append("\n\n");
        if (btReady) {
            sb.append("蓝牙就绪后可直接切回电脑画面（可关闭显示器 Wi-Fi），在 Mac 端设置中选择「蓝牙」并核对上方 Token 即可自动连接。");
        } else {
            sb.append("请使用遥控器允许蓝牙权限，授权后会自动启动蓝牙服务。");
        }
        statusView.setText(sb.toString());
    }

    private boolean isAccessibilityEnabled() {
        String enabled = Settings.Secure.getString(getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        if (enabled == null || enabled.isEmpty()) return false;
        String pkg = getPackageName();
        String shortName = pkg + "/.KeepAliveAccessibilityService";
        String fullName = pkg + "/" + pkg + ".KeepAliveAccessibilityService";
        for (String item : enabled.split(":")) {
            if (shortName.equals(item) || fullName.equals(item)) return true;
        }
        return false;
    }

    private boolean isBatteryOptimizationIgnored() {
        PowerManager pm = getSystemService(PowerManager.class);
        return pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());
    }

    static String token(Context context) {
        return preferences(context).getString(TOKEN_KEY, DEFAULT_TOKEN);
    }

    private static SharedPreferences preferences(Context context) {
        return context.createDeviceProtectedStorageContext()
                .getSharedPreferences("ble_control", Context.MODE_PRIVATE);
    }

    public static final class TokenReceiver extends BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (!SET_TOKEN.equals(intent.getAction())) return;
            String token = decodeToken(intent.getStringExtra("token_hex"));
            if (token == null || !preferences(context).edit().putString(TOKEN_KEY, token).commit()) {
                setResultCode(Activity.RESULT_CANCELED);
                return;
            }
            BleControlService.requestCheck(context);
            setResultCode(Activity.RESULT_OK);
        }

        private static String decodeToken(String hex) {
            if (hex == null || hex.length() < 2 || hex.length() > 226 || hex.length() % 2 != 0) return null;
            byte[] bytes = new byte[hex.length() / 2];
            for (int i = 0; i < bytes.length; i++) {
                int high = Character.digit(hex.charAt(i * 2), 16);
                int low = Character.digit(hex.charAt(i * 2 + 1), 16);
                if (high < 0 || low < 0) return null;
                int value = (high << 4) | low;
                if (value < 32 || value == 127) return null;
                bytes[i] = (byte) value;
            }
            String token = new String(bytes, StandardCharsets.UTF_8);
            return Arrays.equals(bytes, token.getBytes(StandardCharsets.UTF_8)) ? token : null;
        }
    }
}
