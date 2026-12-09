package com.monitorswitch.ble;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.SystemClock;

public final class BootReceiver extends BroadcastReceiver {
    static final String KEEP_ALIVE = "com.monitorswitch.ble.ACTION_KEEP_ALIVE";

    @Override
    public void onReceive(Context context, Intent intent) {
        String action = intent.getAction();
        if (action == null) return;
        switch (action) {
            case Intent.ACTION_BOOT_COMPLETED:
            case Intent.ACTION_LOCKED_BOOT_COMPLETED:
            case Intent.ACTION_MY_PACKAGE_REPLACED:
            case "android.intent.action.QUICKBOOT_POWERON":
            case "miui.intent.action.BOOT_COMPLETED":
            case "mitv.action.STR_BOOT_COMPLETED":
            case KEEP_ALIVE:
                BleControlService.requestCheck(context);
                scheduleCheck(context);
                break;
            default:
                break;
        }
    }

    static void scheduleCheck(Context context) {
        if (!BleControlService.hasBluetoothPermissions(context)) return;
        AlarmManager alarms = context.getSystemService(AlarmManager.class);
        Intent intent = new Intent(context, BootReceiver.class).setAction(KEEP_ALIVE);
        PendingIntent pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE);
        long deadline = SystemClock.elapsedRealtime() + 60_000L;
        if (alarms.canScheduleExactAlarms()) {
            try {
                alarms.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, deadline, pending);
                return;
            } catch (SecurityException ignored) {
                // Exact alarm authorization may have changed since the check.
            }
        }
        alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, deadline, pending);
    }
}
