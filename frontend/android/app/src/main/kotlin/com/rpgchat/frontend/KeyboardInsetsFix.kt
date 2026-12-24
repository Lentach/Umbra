package com.fireplace.app

import android.os.Build
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import androidx.annotation.RequiresApi

/**
 * Lets Flutter work with the keyboard height Android has NOW, also when a
 * movement of the keyboard is broken off. Android 11 and later; older ones have
 * no such movements.
 */
fun installKeyboardInsetsFix(flutterView: View) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
    val parent = flutterView.parent as View
    val fix = KeyboardInsetsFix(flutterView)
    parent.setOnApplyWindowInsetsListener(fix)
    parent.setWindowInsetsAnimationCallback(fix)
}

/**
 * While the keyboard moves, Flutter (`ImeSyncDeferringInsetsCallback`) holds
 * back what Android sends, and ends the movement with the first height it held
 * back. When the app is left just then, that leaves the message box in the
 * middle of the screen, over a keyboard that is gone, until the next keyboard:
 *
 *  - Android sent no height during the movement: Flutter takes the one it kept
 *    from the movement BEFORE (flutter/flutter#191156).
 *  - Android sent a second height: Flutter never looks at it.
 *  - Android 11 cancels a movement before its start and tells nobody
 *    (`InsetsController.cancelAnimation`; from Android 12 on the end always
 *    comes): Flutter goes on holding everything back.
 *
 * This stands at the FlutterView's parent, which hears everything first. It
 * hands Flutter what Android sent last, as the last word of the movement that
 * ends, and ends the movement Android 11 dropped. It passes everything else on
 * unchanged.
 *
 * Flutter's own repair (flutter/flutter#191453, from 3.52 on) covers the first
 * of the three only. Beside it this file does no harm: Flutter takes the last
 * word like any other. The file can go when KeyboardInsetsFixTest stays green
 * without it (#414).
 */
@RequiresApi(Build.VERSION_CODES.R)
internal class KeyboardInsetsFix(private val flutterView: View) :
    WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE),
    View.OnApplyWindowInsetsListener {
    /** What Android handed down last. */
    private var now: WindowInsets? = null

    /** The movement that is announced and has not started. */
    private var announced: WindowInsetsAnimation? = null

    override fun onApplyWindowInsets(parent: View, insets: WindowInsets): WindowInsets =
        parent.onApplyWindowInsets(insets).also { now = it }

    override fun onPrepare(animation: WindowInsetsAnimation) {
        if (!animation.isKeyboard || Build.VERSION.SDK_INT > Build.VERSION_CODES.R) return
        announced = animation
        // Android starts the movement in the next pre-draw or not at all, right
        // after this listener. So what has not started once that pass is over
        // was dropped.
        flutterView.viewTreeObserver.addOnPreDrawListener(
            object : ViewTreeObserver.OnPreDrawListener {
                override fun onPreDraw(): Boolean {
                    flutterView.viewTreeObserver.removeOnPreDrawListener(this)
                    flutterView.post {
                        if (announced !== animation) return@post
                        announced = null
                        giveLastWord(animation)
                        flutterView.dispatchWindowInsetsAnimationEnd(animation)
                    }
                    return true
                }
            },
        )
    }

    override fun onStart(
        animation: WindowInsetsAnimation,
        bounds: WindowInsetsAnimation.Bounds,
    ): WindowInsetsAnimation.Bounds {
        if (announced === animation) announced = null
        return bounds
    }

    override fun onProgress(
        insets: WindowInsets,
        running: MutableList<WindowInsetsAnimation>,
    ): WindowInsets = insets

    // Flutter's own onEnd comes right after this one.
    override fun onEnd(animation: WindowInsetsAnimation) {
        if (animation.isKeyboard) giveLastWord(animation)
    }

    /**
     * Flutter keeps the first insets after an announcement as the ones to end
     * with. Announced once more, it keeps these.
     */
    private fun giveLastWord(animation: WindowInsetsAnimation) {
        val insets = now ?: return
        flutterView.dispatchWindowInsetsAnimationPrepare(animation)
        flutterView.dispatchApplyWindowInsets(insets)
    }

    private val WindowInsetsAnimation.isKeyboard
        get() = typeMask and WindowInsets.Type.ime() != 0
}
