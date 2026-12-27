// Adapted from GopeedLab/gopeed
// (ui/flutter/android/app/src/main/kotlin/com/gopeed/gopeed/GopeedApplication.kt,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

package com.animewitcher.app

import android.app.Application
import android.content.Context
import android.os.Build
import com.pravera.flutter_foreground_task.PreferencesKey

/**
 * Drops a boot start that an earlier install saved before Android 15 forbade
 * it for a `dataSync` foreground service.
 *
 * flutter_foreground_task's `RebootReceiver` reads the saved options when the
 * `BOOT_COMPLETED` broadcast starts the process. That can happen before the
 * upgraded app has ever been opened, so the stale `autoRunOnBoot=true` still
 * starts the service, which Android 15 rejects with
 * `ForegroundServiceStartNotAllowedException` and the app crashes on every
 * boot. `Application.onCreate()` runs before any receiver of the process, so
 * the stale request is dropped here first.
 * https://developer.android.com/about/versions/15/behavior-changes-15#fgs-boot-completed
 */
class AnimeWitcherApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            return
        }
        getSharedPreferences(PreferencesKey.FOREGROUND_TASK_OPTIONS_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(PreferencesKey.AUTO_RUN_ON_BOOT, false)
            .commit()
    }
}
