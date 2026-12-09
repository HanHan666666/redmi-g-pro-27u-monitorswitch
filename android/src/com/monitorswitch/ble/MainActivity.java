package com.monitorswitch.ble;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.WindowManager;
import android.widget.TextView;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;

public final class MainActivity extends Activity {
    static final String SET_TOKEN = "com.monitorswitch.ble.ACTION_SET_TOKEN";
    private static final String DEFAULT_TOKEN = "MonitorSwitchBLE";
    private static final String TOKEN_KEY = "token";

    private final Handler ui = new Handler(Looper.getMainLooper());
    private TextView text;
    private final Runnable update = new Runnable() {
        @Override
        public void run() {
            text.setText("MonitorSwitch BLE\n\n服务：" + BleControlService.status
                    + "\n\nToken：" + token(MainActivity.this));
            ui.postDelayed(this, 1_000);
        }
    };

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        text = new TextView(this);
        int padding = Math.round(24 * getResources().getDisplayMetrics().density);
        text.setPadding(padding, padding, padding, padding);
        text.setTextSize(20);
        setContentView(text);
    }

    @Override
    protected void onStart() {
        super.onStart();
        BleControlService.requestCheck(this);
        ui.post(update);
    }

    @Override
    protected void onStop() {
        ui.removeCallbacks(update);
        super.onStop();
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
