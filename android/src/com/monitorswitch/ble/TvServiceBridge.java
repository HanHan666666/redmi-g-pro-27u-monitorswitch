package com.monitorswitch.ble;

import android.os.IBinder;
import android.os.Parcel;
import android.util.Log;

import java.lang.reflect.Method;

/**
 * 本机直调系统 TvService（mitv.internal.ITvService，tx=3）的薄封装。
 *
 * 等价于 ADB 通道的 {@code service call TvService 3 s16 "sh -c eval${IFS}..."}：
 * {@code service call} 会先写入接口描述符、再把 s16 参数按 writeString16 写进 Parcel，
 * 这里用完全相同的布局直接 transact。命令里的空格必须用字面量 ${IFS} 编码，
 * 由设备端 sh -c eval 展开——换成真实空格会静默失败（与 macos/Sources/Core/Adb.swift 一致）。
 *
 * 本类只接受本应用内部构造的命令：所有 token 走字符白名单，首个 token（跳过
 * CLASSPATH= 前缀）必须是已知程序（am/cp/input/setprop/settings/app_process）之一，
 * 杜绝任何外部输入注入。
 */
final class TvServiceBridge {
    private static final String TAG = "MonitorSwitchBLE";
    private static final String SERVICE = "TvService";
    private static final String DESCRIPTOR = "mitv.internal.ITvService";
    private static final int TRANSACTION_RUN_SYSTEM_COMMAND = 3;
    private static final String IFS = "${IFS}";
    private static final int MAX_COMMAND_LENGTH = 512;
    private static final int MAX_TOKEN_LENGTH = 200;

    /** TvService 以特权身份执行命令，只允许这批已验证的程序。 */
    private static final String[] PROGRAMS = {
            "am", "cp", "input", "setprop", "settings", "/system/bin/app_process",
    };

    private TvServiceBridge() {
    }

    static boolean isAvailable() {
        return binder() != null;
    }

    /** 按 "程序 参数..." 执行一条命令，返回 TvService 是否受理。 */
    static boolean runArgs(String... parts) {
        if (parts == null || parts.length == 0) return false;
        // app_process 需要以 CLASSPATH=... 环境变量前缀开头（与 Adb.swift 的参数顺序一致）。
        int program = isEnvAssignment(parts[0]) ? 1 : 0;
        if (program >= parts.length || !isProgram(parts[program])) {
            Log.w(TAG, "拒绝非白名单的 TvService 程序：" + (program < parts.length ? parts[program] : ""));
            return false;
        }
        StringBuilder encoded = new StringBuilder();
        for (String part : parts) {
            if (!isSafeToken(part)) {
                Log.w(TAG, "拒绝不安全的 TvService 参数");
                return false;
            }
            encoded.append(IFS).append(part);
        }
        return runShell(encoded.toString());
    }

    /**
     * 执行已按 ${IFS} 编码的命令，可用于 ";" 串行多条命令。
     * 入参必须形如 {@code ${IFS}cp${IFS}/a${IFS}/b;${IFS}cp${IFS}/c${IFS}/d}。
     */
    static boolean runShell(String encodedCommand) {
        if (!isSafeCommand(encodedCommand)) {
            Log.w(TAG, "拒绝不安全的 TvService 命令");
            return false;
        }
        return transact("sh -c eval" + encodedCommand);
    }

    private static boolean transact(String command) {
        IBinder service = binder();
        if (service == null) return false;
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(descriptor(service));
            data.writeString(command);
            boolean handled = service.transact(TRANSACTION_RUN_SYSTEM_COMMAND, data, reply, 0);
            if (!handled) Log.w(TAG, "TvService 未受理命令：" + command);
            return handled;
        } catch (Throwable error) {
            Log.w(TAG, "TvService 执行失败：" + command, error);
            return false;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    /**
     * 与 service call 的行为对齐：实际写入 Binder 自报的接口描述符（AIDL 的服务端
     * enforceInterface 也用它校验）；读不到时退回已知的 mitv.internal.ITvService。
     */
    private static String descriptor(IBinder service) {
        try {
            String actual = service.getInterfaceDescriptor();
            if (actual != null && !actual.isEmpty()) return actual;
        } catch (Throwable error) {
            Log.w(TAG, "读取 TvService 接口描述符失败，回退 " + DESCRIPTOR, error);
        }
        return DESCRIPTOR;
    }

    private static IBinder binder() {
        try {
            Class<?> manager = Class.forName("android.os.ServiceManager");
            Method getService = manager.getMethod("getService", String.class);
            Object service = getService.invoke(null, SERVICE);
            return service instanceof IBinder ? (IBinder) service : null;
        } catch (Throwable error) {
            Log.w(TAG, "无法获取系统 " + SERVICE, error);
            return null;
        }
    }

    private static boolean isSafeCommand(String encoded) {
        if (encoded == null || encoded.isEmpty() || encoded.length() > MAX_COMMAND_LENGTH) return false;
        for (String segment : encoded.split(";", -1)) {
            int cursor = 0;
            boolean expectProgram = true;
            while (cursor < segment.length()) {
                if (!segment.startsWith(IFS, cursor)) return false;
                cursor += IFS.length();
                int end = segment.indexOf(IFS, cursor);
                if (end < 0) end = segment.length();
                String token = segment.substring(cursor, end);
                if (!isSafeToken(token)) return false;
                if (expectProgram) {
                    if (isProgram(token)) {
                        expectProgram = false;
                    } else if (!isEnvAssignment(token)) {
                        return false;
                    }
                }
                cursor = end;
            }
            if (expectProgram) return false; // 空命令段或只有环境变量前缀
        }
        return true;
    }

    private static boolean isEnvAssignment(String token) {
        return token != null && token.startsWith("CLASSPATH=") && token.length() > "CLASSPATH=".length();
    }

    private static boolean isSafeToken(String token) {
        if (token == null || token.isEmpty() || token.length() > MAX_TOKEN_LENGTH) return false;
        for (int i = 0; i < token.length(); i++) {
            char c = token.charAt(i);
            boolean safe = c >= 'a' && c <= 'z'
                    || c >= 'A' && c <= 'Z'
                    || c >= '0' && c <= '9'
                    || c == '_' || c == '.' || c == '/' || c == '=' || c == ':' || c == '@' || c == '+' || c == '-';
            if (!safe) return false;
        }
        return true;
    }

    private static boolean isProgram(String token) {
        for (String program : PROGRAMS) {
            if (program.equals(token)) return true;
        }
        return false;
    }
}
