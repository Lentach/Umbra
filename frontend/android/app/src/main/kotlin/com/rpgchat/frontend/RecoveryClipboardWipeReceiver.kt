package com.fireplace.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock

/**
 * Backstop for the 60 s wipe of copied recovery words (decision 162): the Dart
 * timer cannot run in a frozen or killed process, so Copy also schedules ONE
 * inexact alarm to this receiver, which asks the system to clear the clipboard without looking.
 * Stock Android lets an app WRITE the clipboard without focus but not read
 * it there, so there is nothing to compare; some OEMs (MIUI) refuse the write
 * too, silently. This is therefore a best-effort second attempt: Dart cancels
 * the alarm only when it has really settled the words itself.
 *
 * Not exported, no exact-alarm permission, no foreground service.
 */
class RecoveryClipboardWipeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        clear(context)
    }

    companion object {
        private const val REQUEST_CODE = 0x57495045

        /**
         * Asks the system to empty the clipboard. It cannot tell whether the
         * system honoured it: some builds (MIUI's foreground-only
         * WRITE_CLIPBOARD app-op) drop a background write silently. False
         * only when the call threw.
         */
        fun clear(context: Context): Boolean = try {
            val clipboard =
                context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                clipboard.clearPrimaryClip()
            } else {
                clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
            }
            true
        } catch (e: Exception) {
            false
        }

        /** One alarm at most: the same PendingIntent replaces the earlier one. */
        fun schedule(context: Context, delayMs: Long) {
            alarms(context).setAndAllowWhileIdle(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + delayMs,
                pending(context),
            )
        }

        fun cancel(context: Context) {
            alarms(context).cancel(pending(context))
        }

        private fun alarms(context: Context) =
            context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        private fun pending(context: Context): PendingIntent {
            val app = context.applicationContext
            return PendingIntent.getBroadcast(
                app,
                REQUEST_CODE,
                Intent(app, RecoveryClipboardWipeReceiver::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
    }
}
