package com.monitorswitch.ble;

import android.accessibilityservice.AccessibilityService;
import android.view.accessibility.AccessibilityEvent;

public final class KeepAliveAccessibilityService extends AccessibilityService {
    @Override
    protected void onServiceConnected() {
        BleControlService.requestCheck(this);
        BootReceiver.scheduleCheck(this);
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {}

    @Override
    public void onInterrupt() {}
}
