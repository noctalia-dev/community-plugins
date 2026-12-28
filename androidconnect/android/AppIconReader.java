// SPDX-License-Identifier: GPL-2.0-only
package org.androidconnect.icons;

import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.os.Looper;
import android.util.Base64;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStreamReader;
import java.lang.reflect.Constructor;
import java.util.HashSet;
import java.util.Set;

/** One-shot launcher icon export for the already-authorized ADB shell. */
public final class AppIconReader {
    private static final int ICON_SIZE = 96;
    private static final int MAX_PACKAGES = 2048;

    private AppIconReader() {}

    public static void main(String[] args) throws Exception {
        Set<String> requested = new HashSet<>();
        BufferedReader input = new BufferedReader(new InputStreamReader(System.in, "UTF-8"));
        for (int i = 0; i < MAX_PACKAGES; i++) {
            String line = input.readLine();
            if (line == null) {
                break;
            }
            if (line.matches("[A-Za-z_][A-Za-z0-9_.]{0,254}")) {
                requested.add(line);
            }
        }
        if (requested.isEmpty()) {
            return;
        }

        PackageManager packages = systemContext().getPackageManager();
        Intent launcher = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        for (ResolveInfo activity : packages.queryIntentActivities(launcher, 0)) {
            String name = activity.activityInfo.packageName;
            if (requested.contains(name)) {
                try {
                    writeIcon(name, activity.loadIcon(packages));
                    requested.remove(name);
                } catch (RuntimeException error) {
                    System.err.println("Could not read launcher icon for " + name + ": " + error.getMessage());
                }
            }
        }
        for (String name : requested) {
            try {
                writeIcon(name, packages.getApplicationIcon(name));
            } catch (PackageManager.NameNotFoundException | RuntimeException error) {
                System.err.println("Could not read application icon for " + name + ": " + error.getMessage());
            }
        }
    }

    // app_process does not provide the application context an APK would get.
    private static Context systemContext() throws Exception {
        Looper.prepareMainLooper();
        Class<?> type = Class.forName("android.app.ActivityThread");
        Constructor<?> constructor = type.getDeclaredConstructor();
        constructor.setAccessible(true);
        Object thread = constructor.newInstance();
        return (Context) type.getMethod("getSystemContext").invoke(thread);
    }

    private static void writeIcon(String name, Drawable icon) {
        Bitmap bitmap = Bitmap.createBitmap(ICON_SIZE, ICON_SIZE, Bitmap.Config.ARGB_8888);
        try {
            icon.setBounds(0, 0, ICON_SIZE, ICON_SIZE);
            icon.draw(new Canvas(bitmap));
            ByteArrayOutputStream png = new ByteArrayOutputStream();
            if (bitmap.compress(Bitmap.CompressFormat.PNG, 100, png)) {
                System.out.println(name + "\t" + Base64.encodeToString(png.toByteArray(), Base64.NO_WRAP));
            }
        } finally {
            bitmap.recycle();
        }
    }
}
